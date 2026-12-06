import { parseJson, stringifyJson, numberPattern, type Json } from "./json.js";

import {
  bomClass, bracketDelimiterClass, bracketReservedClass,
  conditionalSeparatorClass, controlClass, whiteSpaceClass,
} from "./generated-syntax.js";

const reserved = whiteSpaceClass + '"' + bracketReservedClass + controlClass;
const separator = `[${conditionalSeparatorClass}]`;
const boundary = String.raw` |[\]}]|$`;
const tokenPattern = new RegExp(
  String.raw` +|"(?:[^"\\\x00-\x1f]|\\.)*"|[${bracketDelimiterClass}]|${separator}(?=${boundary})|(?:[^${reserved}]|${separator}(?!${boundary}))+`, "uy",
);
const bareWord = new RegExp(`^[^${reserved}${bomClass}]+$`, "u");
const whiteSpace = new RegExp(`[${whiteSpaceClass}]`, "u");

export type BracketedValue = Token | BracketedValue[] | Map<string, BracketedValue>;

type Token = { start: number; end: number; text: string };
type Part = { token: Token; child?: BracketedValue };

export const spacedEqualsHint = "remove the spaces around `=` or use `: `";
const listColonHint = 'use `{a: 1}` for a map or quote `"a: 1"`';
const mapColonHint = "use `a: 1` or `a=1`";

const mapValueSpaceHint = "quote values containing spaces or use comma-space between map entries";
const mapValueColonHint = "quote values containing colon-space or use comma-space between map entries";
const missingCommaSpaceHint = "use `, ` between entries.";
const missingMapKeyHint = "expected a map key before the separator";
const missingMapValueHint = "expected a value after the map key";
const emptyEntryHint = "expected an entry before the comma";
const trailingCommaHint = "remove the trailing comma or add an entry after it";

export function parseBracketed(text: string): BracketedValue {
  const pattern = new RegExp(tokenPattern);
  let offset = 0;
  const fail = (hint?: string, at = offset): never => {
    const position = [...text.slice(0, at)].length;
    throw new Error("invalid bracketed Tacit at offset " + position + " of the bracketed value" + (hint ? ": " + hint : ""));
  };
  const next = (): Token => {
    const start = offset;
    pattern.lastIndex = start;
    const match = pattern.exec(text);
    if (!match) {
      const hint = text.charCodeAt(start) > 127 && whiteSpace.test(text[start])
        ? "quote words containing Unicode whitespace" : undefined;
      return fail(hint);
    }
    offset = pattern.lastIndex;
    return { start, end: offset, text: match[0] };
  };
  const container = (open: Token): BracketedValue => {
    const close = open.text === "[" ? "]" : "}";
    const parts: Part[] = [];
    let comma = false;
    let closing: Token;
    for (;;) {
      const token = next();
      if (token.text === close) {
        closing = token;
        break;
      }
      if (token.text === "]" || token.text === "}") return fail(undefined, token.start);
      if (token.text === "[" || token.text === "{") parts.push({ token, child: container(token) });
      else {
        parts.push({ token });
        comma ||= token.text === "," && text[token.end] === " ";
      }
    }
    let index = 0;
    const peek = () => parts[index]?.token.text;
    const space = () => {
      if (!peek()?.startsWith(" ")) return false;
      index++;
      return true;
    };
    const error = (hint?: string, part = parts[index]) => fail(hint, part?.token.start ?? closing.start);
    const word = (): Token => {
      const part = parts[index];
      if (!part || part.child || /^[,:=]$/.test(part.token.text) || part.token.text.startsWith(" ")) return error();
      index++;
      return part.token;
    };
    const entry = (): BracketedValue => {
      const part = parts[index];
      if (part?.child) {
        index++;
        return part.child;
      }
      if (peek() === ":") return error(close === "]" ? listColonHint : mapColonHint);
      const first = word();
      if (!comma || first.text.startsWith('"')) return first;
      let end = first.end;
      while (index < parts.length && peek() !== ",") {
        if (peek() === ":") {
          return error(close === "]" ? listColonHint : mapValueColonHint);
        }
        if (peek() === "=") return error(close === "}" ? missingCommaSpaceHint : undefined);
        if (parts[index].child || peek()?.startsWith('"')) return error();
        if (!space()) end = word().end;
      }
      return { start: first.start, end, text: text.slice(first.start, end) };
    };
    const items: BracketedValue[] = [];
    const map = new Map<string, BracketedValue>();
    let explicitMap: boolean | undefined;
    space();
    while (index < parts.length) {
      if (peek() === ",") return error(emptyEntryHint);
      if (close === "]") {
        items.push(entry());
        if (peek() === ":") return error(listColonHint);
      } else {
        if (peek() === ":" || peek() === "=") return error(missingMapKeyHint);
        const name = word();
        const key: unknown = name.text.startsWith('"') ? parseJson(name.text) : name.text;
        if (typeof key !== "string" || map.has(key)) return error(undefined, { token: name });
        const before = space();
        const explicit = peek() === "=" || peek() === ":";
        if (explicitMap !== undefined && explicitMap !== explicit) {
          return error(explicitMap ? mapValueSpaceHint : undefined, { token: name });
        }
        explicitMap = explicit;
        switch (peek()) {
          case "=":
            index++;
            if (before || space()) return error(spacedEqualsHint);
            break;
          case ":":
            index++;
            if (!space()) return error(index === parts.length ? missingMapValueHint : mapColonHint);
            break;
          default:
            if (!before) return error(mapColonHint, { token: name });
        }
        if (index === parts.length || peek() === ",") return error(missingMapValueHint);
        map.set(key, entry());
      }
      const last = parts[index - 1]?.token.text;
      const gap = space();
      if (index === parts.length) break;
      if (peek() === "," && index + 1 === parts.length) return error(trailingCommaHint);
      if (comma) {
        if (peek() !== ",") return error(close === "}" ? missingCommaSpaceHint : undefined);
        index++;
        if (!space()) return error();
        if (index === parts.length) return error(trailingCommaHint);
      } else if (!gap) {
        const missingCommaSpace = close === "}" && (peek() === ":" || peek() === "=") &&
          last && !last.startsWith('"') && last.includes(",");
        return error(missingCommaSpace ? missingCommaSpaceHint : undefined);
      }
    }
    return close === "]" ? items : map;
  };
  const open = next();
  if (open.text !== "[" && open.text !== "{") return fail(undefined, open.start);
  const result = container(open);
  if (offset !== text.length) return fail();
  return result;
}

/** Find the end of one bracketed token without interpreting its contents. */
export function bracketedEnd(text: string, start = 0): number | undefined {
  if (text[start] !== "[" && text[start] !== "{") return;
  const delimiters: string[] = [];
  const tokens = /"(?:[^"\\\x00-\x1f]|\\.)*"|["[\]{}\r\n]/g;
  tokens.lastIndex = start;
  for (let match = tokens.exec(text); match; match = tokens.exec(text)) {
    switch (match[0]) {
      case "[": delimiters.push("]"); break;
      case "{": delimiters.push("}"); break;
      case "]": case "}":
        if (delimiters.pop() !== match[0]) return;
        if (!delimiters.length) return tokens.lastIndex;
        break;
      case '"': case "\r": case "\n": return;
    }
  }
}

export function printBracketed(value: Json, separator: "space" | "equals" | "colon" = "equals", commaLists = false): string {
  if (Array.isArray(value)) return "[" + value.map(item => printBracketed(item, separator, commaLists)).join(commaLists ? ", " : " ") + "]";
  if (value instanceof Map) {
    const glue = separator === "space" ? " " : separator === "colon" ? ": " : "=";
    const entries = [...value].map(([key, child]) =>
      (bareWord.test(key) ? key : stringifyJson(key)) + glue + printBracketed(child, separator, commaLists));
    return "{" + entries.join(" ") + "}";
  }
  return typeof value === "string" && bareWord.test(value) &&
    !numberPattern.test(value) && !/^-?0[0-9]/.test(value) && !["true", "false", "null"].includes(value) ? value : stringifyJson(value);
}
