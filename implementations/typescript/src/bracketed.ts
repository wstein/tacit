import { JsonNumber, jsonContainerAt, numberPattern, parseJson, stringifyJson, type Json } from "./json.js";

const tokenPattern = /[ \t\r\n]+|"(?:[^"\\\x00-\x1f]|\\.)*"|[\[\]{}=,:]|[^\s"\[\]{},:=\x00-\x1f\x7f]+/y;
const bareWord = /^[^\s"\[\]{},:=\x00-\x1f\x7f]+$/;
const whitespace = /^[ \t\r\n]+$/;

function readBracketed(text: string, start: number, complete: boolean): { value: Json; end: number } {
  const pattern = new RegExp(tokenPattern);
  let offset = start;
  let token: string | undefined;
  let tokenStart = start;
  const fail = (hint?: string): never => {
    const codePointOffset = [...text.slice(start, offset)].length;
    throw new Error(`invalid bracketed Tacit at offset ${codePointOffset} of the bracketed value${hint ? `: ${hint}` : ""}`);
  };
  const advance = () => {
    tokenStart = offset;
    pattern.lastIndex = offset;
    token = pattern.exec(text)?.[0];
    if (!token && offset < text.length) fail();
    offset = pattern.lastIndex || offset;
  };
  const space = () => {
    if (!token || !whitespace.test(token)) return false;
    advance();
    return true;
  };
  const is = (expected: string) => token === expected;
  const separator = (close: string) => {
    const spaced = space();
    if (is(",")) {
      advance();
      space();
      if (is(close)) fail("expected an entry after the comma");
    } else if (!spaced && !is(close)) {
      rejectUnexpected();
    }
  };
  const rejectUnexpected = (): never => {
    if (is(":")) {
      offset = tokenStart;
      fail("Quote values containing a colon, such as URLs");
    }
    return fail("separate entries with a space or a comma");
  };
  const word = (): string => {
    if (token === undefined || !(token.startsWith('"') || bareWord.test(token))) return rejectUnexpected();
    const current = token;
    advance();
    return current;
  };
  const value = (nested = false): Json => {
    if (is("[") || is("{")) {
      const json = jsonContainerAt(text, tokenStart);
      if (json) {
        offset = json.end;
        if (nested) advance();
        return json.value;
      }
    }
    if (is("[")) {
      advance();
      space();
      const items: Json[] = [];
      while (!is("]")) {
        items.push(value(true));
        separator("]");
      }
      if (nested) advance();
      return items;
    }
    if (is("{")) {
      advance();
      space();
      const entries = new Map<string, Json>();
      let style: "explicit" | "space" | undefined;
      while (!is("}")) {
        const name = word();
        const key = name.startsWith('"') ? parseJson(name) as string : name;
        const spaced = space();
        const explicit = is("=") || is(":");
        const mode = explicit ? "explicit" : "space";
        if ((style && style !== mode) || entries.has(key) || (!explicit && !spaced)) {
          fail("use : or = between a key and its value, and quote keys containing a colon");
        }
        style = mode;
        if (explicit) {
          advance();
          space();
        }
        entries.set(key, value(true));
        separator("}");
      }
      if (nested) advance();
      return entries;
    }
    const current = word();
    if (current.startsWith('"')) return parseJson(current);
    if (current === "true" || current === "false") return current === "true";
    if (current === "null") return null;
    return numberPattern.test(current) ? new JsonNumber(current) : current;
  };
  advance();
  if (!is("[") && !is("{")) fail();
  const result = value();
  if (complete && !/^[ \t\r\n]*$/.test(text.slice(offset))) fail();
  return { value: result, end: offset };
}

export function parseBracketed(text: string): Json {
  return readBracketed(text, 0, true).value;
}

export function bracketedContainerAt(text: string, start = 0): { end: number } | undefined {
  if (text[start] !== "[" && text[start] !== "{") return;
  try {
    return { end: readBracketed(text, start, false).end };
  } catch {
    return;
  }
}

export function isBracketedValue(text: string): boolean {
  const match = bracketedContainerAt(text);
  return match !== undefined && (match.end === text.length || whitespace.test(text.slice(match.end)));
}

export function printBracketed(value: Json, separator: "space" | "equals" = "equals"): string {
  if (Array.isArray(value)) return "[" + value.map(item => printBracketed(item, separator)).join(" ") + "]";
  if (value instanceof Map) {
    const glue = separator === "space" ? " " : "=";
    const entries = [...value].map(([key, child]) =>
      (bareWord.test(key) ? key : stringifyJson(key)) + glue + printBracketed(child, separator));
    return "{" + entries.join(" ") + "}";
  }
  return typeof value === "string" && bareWord.test(value) &&
    !numberPattern.test(value) && !/^-?0[0-9]/.test(value) && !["true", "false", "null"].includes(value) ? value : stringifyJson(value);
}
