import { spacedEqualsHint } from "./bracketed.js";
import { TacitError } from "./errors.js";
import { jsonContainerAt, parseJson, quotedLength } from "./json.js";
import { bracketedContainer, bracketedEnd, controlCharacter, edgeWhitespace, marker, protectedWhitespace, type Line } from "./lexer.js";

export const simpleListWord = (text: string) =>
  text.length > 0 && !text.startsWith('"') && !bracketedContainer(text) && !text.includes(" ") && !controlCharacter.test(text);

export function simpleListTokens(text: string, line: number, allowBracketedContainers = false, rejectBracketed = false): string[] | undefined {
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
      const word = text.slice(start, end);
      if (rejectBracketed && bracketedContainer(word)) {
        throw new TacitError("invalid bare inline list item", line);
      }
      if (!simpleListWord(word)) return;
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

// Commas inside balanced containers at token boundaries do not split positions.
const positionalCommaSeparator = /(?<![^ =])"(?:[^"\\]|\\.)*"|(?<![^ =])[\[{(]|, /g;

export function commaListWord(text: string): boolean {
  return !edgeWhitespace(text) && !text.startsWith(",") && !text.endsWith(",") &&
    !text.includes(", ") && !text.includes('"') && simpleListWord(text.replaceAll(" ", ""));
}

function commaSeparatedTokens(text: string, line: number, positional = false): string[] | undefined {
  const kind = positional ? "positional" : "list";
  const tokens: string[] = [];
  let start = 0;
  let containerEnd = 0;
  for (const match of text.matchAll(positional ? positionalCommaSeparator : commaListSeparator)) {
    if (match.index < containerEnd) continue;
    if (match[0] !== ", ") {
      if (positional && match[0].length === 1) {
        containerEnd = bracketedEnd(text, match.index) ?? match.index + 1;
      }
      continue;
    }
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
  const words = simpleListTokens(text, line, false, true);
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
        key = parseJson(text.slice(start, separator)) as string;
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

export function splitKey(line: Line): [string, string | undefined] {
  const { text } = line;
  let key: string;
  let rest: string;
  if (text.startsWith('"')) {
    try {
      const length = quotedLength(text);
      key = parseJson(text.slice(0, length)) as string;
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

export function requireIndent(line: Line, indent: number): void {
  if (line.indent !== indent) throw new TacitError(`expected indent ${indent}, got ${line.indent}`, line.number);
}

export function tableKeys(line: Line): string[] {
  const keys = tableCells(line).map(key => {
    if (key.startsWith('"')) return splitKey({ ...line, text: key })[0];
    if (key.includes("=")) throw new TacitError("quote object keys containing =", line.number);
    return key;
  });
  if (new Set(keys).size !== keys.length) throw new TacitError("duplicate table key", line.number);
  return keys;
}

export function tableCells(line: Line): string[] {
  let text = line.text;
  const result: string[] = [];
  while (text) {
    let size: number;
    if (text.startsWith('"')) {
      try { size = quotedLength(text); }
      catch { throw new TacitError("unterminated quoted cell", line.number); }
      if (size < text.length && !text.startsWith("  ", size)) {
        throw new TacitError("expected two spaces between cells", line.number);
      }
    } else {
      const boundary = bracketedEnd(text) ?? jsonContainerAt(text)?.end;
      if (boundary !== undefined && (boundary === text.length || text.startsWith("  ", boundary))) {
        size = boundary;
      } else {
        const gap = text.search(/ {2,}/);
        size = gap < 0 ? text.length : gap;
      }
    }
    result.push(text.slice(0, size));
    text = text.slice(size).replace(/^ +/, "");
  }
  return result;
}

export function tableRow(line: Line, columnCount: number): string[] {
  const tokens = tableCells(line);
  if (tokens.length !== columnCount) {
    throw new TacitError(`expected ${columnCount} cells, got ${tokens.length}`, line.number);
  }
  return tokens;
}

export function extendedTableRow(line: Line, columnCount: number): string[] {
  const tokens = simpleListTokens(line.text, line.number);
  if (marker(line.text) || !tokens || tokens.length > columnCount) {
    throw new TacitError("invalid table row", line.number);
  }
  return tokens;
}

/** Yield each record before scanning the next so decoding errors retain their precedence. */
export function* groupedRecordRanges(
  lines: Line[], start: number, end: number, indent: number, keysAt: (line: Line) => string[],
): Generator<[number, number]> {
  let group = start;
  const seen = new Set<string>();
  for (let index = start; index < end; index++) {
    const line = lines[index];
    if (!line.text || line.indent > indent) continue;
    requireIndent(line, indent);
    if (marker(line.text)) throw new TacitError("marker in an unmarked array", line.number);
    const keys = keysAt(line);
    let previous = index - 1;
    while (previous >= group && lines[previous].comment) previous--;
    const blank = previous >= group && !lines[previous].text;
    if (index > group && (blank || keys.some(key => seen.has(key)))) {
      yield [group, index];
      group = index;
      seen.clear();
    }
    for (const key of keys) seen.add(key);
  }
  yield [group, end];
}
