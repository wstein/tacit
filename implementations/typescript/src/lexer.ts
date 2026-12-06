import { TacitError } from "./errors.js";
import { bomClass, controlClass, whiteSpaceClass } from "./generated-syntax.js";
import { jsonContainerAt } from "./json.js";

export const controlCharacter = new RegExp(`[${controlClass}]`, "u");
export const quotedTokenPattern = String.raw`"(?:[^"\\${controlClass}]|\\(?:["\\/bfnrt]|u[0-9a-fA-F]{4}))*"`;
// A tab can be data in a comment or text block. LF is a line separator.
export const invalidPhysicalControl = new RegExp(`(?![\t\n])[${controlClass}]`, "u");

export const marker = (text: string) => text === "-" || text.startsWith("- ");
export const bracketedContainer = (text: string) => text.startsWith("[") || text.startsWith("{") || text.startsWith("(");
const protectedClass = whiteSpaceClass + bomClass;
export const protectedWhitespace = new RegExp(`[${protectedClass}]`, "u");
const tableHeading = new RegExp(`^[^${protectedClass}=]+ {2,}[^${protectedClass}]`, "u");
const edgeSpace = new RegExp(`^[${protectedClass}]|[${protectedClass}]$`, "u");
export const tableHeader = (text: string) =>
  !text.startsWith('"') && tableHeading.test(text);
export const edgeWhitespace = (text: string) =>
  edgeSpace.test(text);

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

export const openingDelimiters: ReadonlyMap<string, string> =
  new Map([["[", "]"], ["{", "}"], ["(", ")"]]);

/** Find the end of one bracketed token without interpreting its contents. */
export function bracketedEnd(text: string, start = 0): number | undefined {
  if (!openingDelimiters.has(text[start])) return;
  const stack: string[] = [];
  const tokens = new RegExp(String.raw`${quotedTokenPattern}|["[\]{}()\r]`, "g");
  tokens.lastIndex = start;
  for (let match = tokens.exec(text); match; match = tokens.exec(text)) {
    switch (match[0]) {
      case "[": stack.push("]"); break;
      case "{": stack.push("}"); break;
      case "(": stack.push(")"); break;
      case "]": case "}": case ")":
        if (stack.pop() !== match[0]) return;
        if (!stack.length) return tokens.lastIndex;
        break;
      case '"': case "\r": return;
    }
  }
}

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
        const close = openingDelimiters.get(token);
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

export const schemaHeaderPrefix = (text: string) => /^\$schema:? /.test(text);

export function headerLine(lines: Line[]): Line | undefined {
  const first = lines.find(line => line.text);
  if (first?.indent === 0 && schemaHeaderPrefix(first.text)) return first;
}

export interface RawControl {
  raw: string;
  line: number;
  offset: number;
}

/** Find the first disallowed physical control. The decoder supplies context for its diagnostic. */
export function firstRawControl(source: string): RawControl | undefined {
  const physical = source.split("\n");
  if (!source.isWellFormed()) {
    const line = physical.findIndex(raw => !raw.isWellFormed()) + 1;
    throw new TacitError("unpaired Unicode surrogate", line);
  }
  for (const [index, raw] of physical.entries()) {
    const end = index < physical.length - 1 && raw.endsWith("\r") ? -1 : raw.length;
    const offset = raw.slice(0, end).search(invalidPhysicalControl);
    if (offset >= 0) return { raw, line: index + 1, offset };
  }
}
