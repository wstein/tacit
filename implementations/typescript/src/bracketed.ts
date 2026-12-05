import { parseJson, stringifyJson, numberPattern, type Json } from "./json.js";

const tokenPattern = / +|"(?:[^"\\\x00-\x1f]|\\.)*"|[\[\]{}=]|[,:](?= |[\]}]|$)|(?:[^\p{White_Space}"\[\]{}=,:\x00-\x1f\x7f]|[,:](?! |[\]}]|$))+/uy;
const bareWord = /^[^\p{White_Space}"\[\]{},:=\x00-\x1f\x7f]+$/u;

export type BracketedValue = Token | BracketedValue[] | Map<string, BracketedValue>;

type Token = { start: number; end: number; text: string };
type Part = { token: Token; child?: BracketedValue };

export const spacedEqualsHint = "remove the spaces around `=` or use `: `";
const listColonHint = 'use `{a: 1}` for a map or quote `"a: 1"`';
const mapColonHint = "use `a: 1` or `a=1`";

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
    if (!match) return fail();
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
        if (peek() === ":") return error(close === "]" ? listColonHint : mapColonHint);
        if (peek() === "=" || parts[index].child || peek()?.startsWith('"')) return error();
        if (!space()) end = word().end;
      }
      return { start: first.start, end, text: text.slice(first.start, end) };
    };
    const items: BracketedValue[] = [];
    const map = new Map<string, BracketedValue>();
    let explicitMap: boolean | undefined;
    space();
    while (index < parts.length) {
      if (close === "]") {
        items.push(entry());
        if (peek() === ":") return error(listColonHint);
      } else {
        const name = word();
        const key: unknown = name.text.startsWith('"') ? parseJson(name.text) : name.text;
        if (typeof key !== "string" || map.has(key)) return error(undefined, { token: name });
        const before = space();
        const explicit = peek() === "=" || peek() === ":";
        if (explicitMap !== undefined && explicitMap !== explicit) return error();
        explicitMap = explicit;
        switch (peek()) {
          case "=":
            index++;
            if (before || space()) return error(spacedEqualsHint);
            break;
          case ":":
            index++;
            if (!space()) return error(mapColonHint);
            break;
          default:
            if (!before) return error(mapColonHint, { token: name });
        }
        map.set(key, entry());
      }
      const gap = space();
      if (index === parts.length) break;
      if (comma) {
        if (peek() !== ",") return error();
        index++;
        if (!space() || index === parts.length) return error();
      } else if (!gap) return error();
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
