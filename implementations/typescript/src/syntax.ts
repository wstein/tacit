import { bomClass, whiteSpaceClass } from "./generated-syntax.js";
import { JsonNumber, jsonContainerAt, numberPattern, parseJson, quotedLength, type Json } from "./json.js";
import { bracketedEnd, spacedEqualsHint } from "./bracketed.js";
import { allows, container, emptyType, type Effective } from "./schema.js";

export class TacitError extends Error {
  constructor(message: string, readonly line?: number, readonly kind: "syntax" | "type" = "syntax", readonly column?: number) {
    super(line === undefined ? message : `line ${line}: ${message}`);
  }
}
export const marker = (text: string) => text === "-" || text.startsWith("- ");
export const compact = (s: Effective) => allows(s, "object") && !allows(s, "string");
export const bracketedContainer = (text: string) => text.startsWith("[") || text.startsWith("{") || text.startsWith("(");
const protectedClass = whiteSpaceClass + bomClass;
export const protectedWhitespace = new RegExp(`[${protectedClass}]`, "u");
const tableHeading = new RegExp(`^[^${protectedClass}=]+ {2,}[^${protectedClass}]`, "u");
const edgeSpace = new RegExp(`^[${protectedClass}]|[${protectedClass}]$`, "u");
export const tableHeader = (text: string) =>
  !text.startsWith('"') && tableHeading.test(text);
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

export const simpleListWord = (text: string) =>
  text.length > 0 && !text.startsWith('"') && !bracketedContainer(text) && !/[ \x00-\x1f\x7f]/.test(text);

export const simpleListSchema = (s: Effective) =>
  allows(s, "array") && !allows(s, "object") && !allows(s, "string");

export function simpleListTokens(text: string, line: number, allowBracketedContainers = false): string[] | undefined {
  const tokens: string[] = [];
  let start = 0;
  while (start < text.length) {
    let end: number;
    if (text[start] === '"') {
      try { end = start + quotedLength(text, start); }
      catch { throw new TacitError("unterminated quoted list item", line); }
      if (end < text.length && text[end] !== " ") {
        throw new TacitError("expected space after quoted list item", line);
      }
    } else if (allowBracketedContainers && bracketedContainer(text.slice(start))) {
      const boundary = bracketedEnd(text, start) ?? jsonContainerAt(text, start)?.end;
      if (boundary === undefined || (boundary < text.length && text[boundary] !== " ")) return;
      end = boundary;
    } else {
      const space = text.indexOf(" ", start);
      end = space < 0 ? text.length : space;
      if (!simpleListWord(text.slice(start, end))) return;
    }
    tokens.push(text.slice(start, end));
    start = end;
    while (text[start] === " ") start++;
  }
  return tokens;
}

export const schemaRefWord = (word: string) => !/^["[{(]/.test(word) && /[#/:]/.test(word);

export const simpleMapKey = (text: string) =>
  simpleListWord(text) && !protectedWhitespace.test(text) && !text.startsWith("#") &&
  text !== "-" && !(text.length > 1 && text.endsWith(":"));

// A quote inside a bare word does not begin a quoted item.
const commaListSeparator = /(?<![^ ])"(?:[^"\\]|\\.)*"|, /g;

// Assignments may contain quoted values immediately after the equals sign.
const positionalCommaSeparator = /(?<![^ =])"(?:[^"\\]|\\.)*"|=(?=[\[{(])|, /g;

export const edgeWhitespace = (text: string) =>
  edgeSpace.test(text);

export function commaListWord(text: string): boolean {
  return !edgeWhitespace(text) && !text.startsWith(",") && !text.endsWith(",") &&
    !text.includes(", ") && !text.includes('"') && simpleListWord(text.replaceAll(" ", ""));
}

function commaSeparatedTokens(text: string, line: number, positional = false): string[] | undefined {
  const kind = positional ? "positional" : "list";
  const tokens: string[] = [];
  let start = 0;
  let assignmentEnd = 0;
  for (const match of text.matchAll(positional ? positionalCommaSeparator : commaListSeparator)) {
    if (match.index < assignmentEnd) continue;
    if (match[0] === "=") {
      assignmentEnd = bracketedEnd(text, match.index + 1) ?? match.index + 1;
      continue;
    }
    if (match[0] !== ", ") continue;
    tokens.push(text.slice(start, match.index));
    start = match.index + 2;
    if (text[start] === " ") throw new TacitError(`use one space after a ${kind} comma`, line);
  }
  if (tokens.length) {
    tokens.push(text.slice(start));
    for (const token of tokens) {
      if (!(token.startsWith('"') ? validJson(token) && !edgeWhitespace(token) :
        commaListWord(token) && (!positional || !token.includes("=")))) {
        throw new TacitError(`invalid comma-separated ${positional ? "positional value" : "list item"}`, line);
      }
    }
    return tokens;
  }

}

export function inlineListTokens(text: string, line: number): string[] | undefined {
  const comma = commaSeparatedTokens(text, line);
  if (comma) return comma;
  const words = simpleListTokens(text, line);
  if (words?.some(word => word.startsWith(",") || word.endsWith(","))) {
    throw new TacitError("leading or trailing comma in inline list item", line);
  }
  return words;
}

export const bareAssignmentKey = (text: string) => simpleMapKey(text) && !text.includes("=");

export const bareMapKey = (text: string) => text.length > 1 ? text.replace(/:$/, "") : text;
export const mapValueToken = (text: string) => text.startsWith('"') || simpleListWord(text) || (bracketedContainer(text) && (bracketedEnd(text) === text.length || validJson(text)));

/** Recognize a complete sequence of key=value tokens, including JSON strings. */
export function assignmentPairs(text: string, minimum: number, line?: number, diagnoseFirst = false): [string, string][] | undefined {
  if (!text.includes("=")) return;
  const pairs: [string, string][] = [];
  let start = 0;
  while (start < text.length) {
    const diagnose = line !== undefined && (diagnoseFirst || pairs.length > 0);
    let key: string;
    let separator: number;
    if (text[start] === '"') {
      try {
        separator = start + quotedLength(text, start);
        key = JSON.parse(text.slice(start, separator)) as string;
      } catch {
        return;
      }
      if (text[separator] !== "=") {
        if (diagnose && /^ +=/.test(text.slice(separator))) {
          throw new TacitError(spacedEqualsHint, line);
        }
        return;
      }
    } else {
      separator = text.indexOf("=", start);
      if (separator <= start) return;
      key = text.slice(start, separator);
      if (!bareAssignmentKey(key)) {
        const trimmed = key.replace(/ +$/, "");
        if (diagnose && trimmed !== key && bareAssignmentKey(trimmed)) {
          throw new TacitError(spacedEqualsHint, line);
        }
        return;
      }
    }
    const valueStart = separator + 1;
    if (diagnose && text[valueStart] === " ") {
      throw new TacitError(spacedEqualsHint, line);
    }
    let end: number;
    if (text[valueStart] === '"') {
      try { end = valueStart + quotedLength(text, valueStart); }
      catch { return; }
      if (end < text.length && text[end] !== " ") return;
    } else if (bracketedContainer(text.slice(valueStart))) {
      const boundary = bracketedEnd(text, valueStart) ?? jsonContainerAt(text, valueStart)?.end;
      if (boundary === undefined || (boundary < text.length && text[boundary] !== " ")) return;
      end = boundary;
    } else {
      const space = text.indexOf(" ", valueStart);
      end = space < 0 ? text.length : space;
      if (!simpleListWord(text.slice(valueStart, end))) return;
    }
    pairs.push([key, text.slice(valueStart, end)]);
    start = end;
    while (text[start] === " ") start++;
  }
  if (pairs.length >= minimum) return pairs;
}

/**
 * Positional values first, then key=value pairs, as with named arguments.
 * Returns undefined if an unquoted word is neither a plain token nor part of
 * a well-formed assignment tail.
 */
export function positionalSplit(text: string, line: number, allowCommas = false): [string[], [string, string][], comma?: true] | undefined {
  if (allowCommas) {
    const comma = commaSeparatedTokens(text, line, true);
    if (comma) return [comma, [], true];
  }
  const words: string[] = [];
  let start = 0;
  while (start < text.length) {
    const pairs = assignmentPairs(text.slice(start), 1);
    if (pairs) return [words, pairs];
    let end: number;
    if (text[start] === '"') {
      try { end = start + quotedLength(text, start); }
      catch { throw new TacitError("unterminated string", line); }
      if (!validJson(text.slice(start, end))) throw new TacitError("invalid quoted positional value", line);
      if (end < text.length && text[end] !== " ") throw new TacitError("expected space after quoted value", line);
    } else {
      const space = text.indexOf(" ", start);
      end = space < 0 ? text.length : space;
      const word = text.slice(start, end);
      if (!simpleListWord(word)) return;
      if (word.includes("=")) {
        throw new TacitError(`positional value after a named value, or quote ${JSON.stringify(word)}`, line);
      }
    }
    words.push(text.slice(start, end));
    start = end;
    while (text[start] === " ") start++;
  }
  return [words, []];
}

export function validJson(text: string): boolean {
  try { parseJson(text); return true; }
  catch { return false; }
}

export function inline(text: string, s: Effective, line: number): Json {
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

// Only a quote at a token boundary protects comment markers on its line.
export function lineCommentOffset(line: string): number | undefined {
  const tokens = /(?<![^ =\[{(])"(?:[^"\\\r\n]|\\.)*(?:"|$)|^ *#|(?<= )#(?= )/gm;
  for (const match of line.matchAll(tokens)) {
    if (!match[0].startsWith('"') && match[0].endsWith("#")) return match.index + match[0].length - 1;
  }
}

export interface Line {
  number: number;
  start: number;
  end: number;
  indent: number;
  raw: string;
  text: string;
  comment: boolean;
  inlineComment?: number;
  commentOwner?: number;
}

export function openJsonToken(text: string): boolean {
  for (const match of text.matchAll(/(?:^|[ =])[\[{(]/g)) {
    const start = match.index + match[0].length - 1;
    const boundary = text[start] === "(" ? bracketedEnd(text, start) : jsonContainerAt(text, start);
    if (!boundary) return true;
  }
  return false;
}

const openingDelimiters: Record<string, string> = { "[": "]", "{": "}", "(": ")" };

function multilineContainer(source: string, start: number, end: number):
  { end: number; text: string } | undefined {
  const stack: { indent: number; close: string }[] = [];
  const chunks: string[] = [];
  const tokens = /(?<![^ =\[\{(])"(?:[^"\\\r\n]|\\.)*(?:"|$)|[\[\]{}()]/g;
  let continued = false;
  for (;;) {
    const raw = source.slice(start, end).replace(/\r$/, "");
    const offset = lineCommentOffset(raw);
    const line = raw.slice(0, offset).replace(/ +$/, "");
    const depth = /^[ \t]*/.exec(line)![0].length;
    const active = stack.at(-1);
    if (active && line && depth < active.indent + Number(line[depth] !== active.close)) return;
    if (active && stack.length === 1 && chunks.length === 1 && depth === active.indent &&
        line.slice(depth).startsWith(active.close + " ") && !line.includes("=")) return;
    if (line) {
      for (const match of line.matchAll(tokens)) {
        const token = match[0];
        if (token.startsWith('"')) {
          if (stack.length && (token.length === 1 || !token.endsWith('"'))) return;
          continue;
        }
        const close = openingDelimiters[token];
        if (close) {
          if (stack.length || match.index === 0 || /[ =]/.test(line[match.index - 1])) {
            stack.push({ indent: depth, close });
          }
        } else if (stack.length && token !== stack.pop()!.close) {
          return;
        }
      }
      chunks.push(line.slice(depth));
    }
    // Keep logical line breaks until the typer selects container syntax.
    if (!stack.length) return continued ? { end, text: chunks.join("\n") } : undefined;
    if (end === source.length) return;
    continued = true;
    start = end + 1;
    const newline = source.indexOf("\n", start);
    end = newline < 0 ? source.length : newline;
  }
}

export function scan(source: string, multilineJson = false, firstLine = 1): Line[] {
  const lines: Line[] = [];
  let start = 0;
  let number = firstLine;
  while (start <= source.length) {
    const newline = source.indexOf("\n", start);
    let end = newline < 0 ? source.length : newline;
    const first = source.slice(start, end);
    const indent = /^ */.exec(first)![0].length;
    const comment = first[indent] === "#";
    const inlineComment = comment ? undefined : lineCommentOffset(first);
    const folded = multilineJson && !comment && newline >= 0
      ? multilineContainer(source, start, end) : undefined;
    if (folded) end = folded.end;
    const raw = source.slice(start, end).replace(/[ \r]+$/, "");
    lines.push({ number, start, end, indent, raw, text: comment ? "" : folded?.text ?? raw.slice(indent, inlineComment).replace(/ +$/, ""), comment, inlineComment });
    number += raw.split("\n").length;
    start = end + 1;
  }
  return lines;
}

export function splitKey(line: Line): [string, string | undefined] {
  const { text } = line;
  let key: string;
  let rest: string;
  if (text.startsWith('"')) {
    try {
      const length = quotedLength(text);
      key = JSON.parse(text.slice(0, length)) as string;
      rest = text.slice(length).replace(/^:/, "");
    } catch (error) {
      throw new TacitError(`invalid quoted key: ${(error as Error).message}`, line.number);
    }
  } else {
    const gap = text.indexOf(" ");
    key = gap === -1 ? text : text.slice(0, gap);
    rest = gap === -1 ? "" : text.slice(gap);
    if (key.endsWith("=") && rest.startsWith(" ")) throw new TacitError(spacedEqualsHint, line.number);
    if (key.includes("=")) throw new TacitError("quote object keys containing =", line.number);
    if (key.length > 1 && key.endsWith(":")) key = key.slice(0, -1);
  }
  if (/^ +=/.test(rest) || /^= +/.test(rest)) throw new TacitError(spacedEqualsHint, line.number);
  if (rest && !rest.startsWith(" ")) throw new TacitError("expected space after key", line.number);
  return [key, rest ? rest.replace(/^ +/, "") : undefined];
}

export const schemaHeaderPrefix = (text: string) => /^\$schema:? /.test(text);

export function headerLine(lines: Line[]): Line | undefined {
  const first = lines.find(line => line.text);
  if (first?.indent === 0 && schemaHeaderPrefix(first.text)) return first;
}

export function readHeader(line: Line): string {
  const token = splitKey(line)[1]!;
  return inline(token, { types: new Set(["string"]) }, line.number) as string;
}
