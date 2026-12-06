import { parseJson, stringifyJson, numberPattern, type Json } from "./json.js";

import {
  bomClass, bracketDelimiterClass, bracketReservedClass,
  conditionalSeparatorClass, controlClass, whiteSpaceClass,
} from "./generated-syntax.js";

const reserved = whiteSpaceClass + '"' + bracketReservedClass + controlClass;
const separator = `[${conditionalSeparatorClass}]`;
const boundary = String.raw` |[\]})]|$`;
const tokenPattern = new RegExp(
  String.raw` +|"(?:[^"\\\x00-\x1f\x7f]|\\(?:["\\/bfnrt]|u[0-9a-fA-F]{4}))*"|([${bracketDelimiterClass}]|${separator}(?=${boundary}))|(?:[^${reserved}]|${separator}(?!${boundary}))+`, "uy",
);
const bareWord = new RegExp(`^[^${reserved}${bomClass}]+$`, "u");
const whiteSpace = new RegExp(`[${whiteSpaceClass}]`, "u");

export type BracketedValue = Token | BracketedValue[] | Map<string, BracketedValue> | Arguments;
export class Arguments {
  constructor(readonly entries: { key?: string; value: BracketedValue }[]) {}
}
const delimiters = new Map([["[", "]"], ["{", "}"], ["(", ")"]]);

type Token = { start: number; end: number; text: string; punctuation?: string };
type Part = { token: Token; child?: BracketedValue };

export const spacedEqualsHint = "remove the spaces around `=` or use `: `";
const listColonHint = 'use `{a: 1}` for a map or quote `"a: 1"`';
const mapColonHint = "use `{a: 1}` or `(a=1)`";
const argumentColonHint = "use `key=value` for named arguments";

const mapValueSpaceHint = "quote values containing spaces or use comma-space between map entries";
const mapValueColonHint = "quote values containing colon-space or use comma-space between map entries";
const missingCommaSpaceHint = "use `, ` between entries.";
const missingMapKeyHint = "expected a map key before the separator";
const missingMapValueHint = "expected a value after the map key";
const emptyEntryHint = "expected an entry before the comma";
const trailingCommaHint = "remove the trailing comma or add an entry after it";

export function parseBracketed(text: string, source = text): BracketedValue {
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
    return { start, end: offset, text: match[0], punctuation: match[1] };
  };
  const container = (open: Token): BracketedValue => {
    const close = delimiters.get(open.text);
    const parts: Part[] = [];
    let comma = false;
    let closing: Token;
    for (;;) {
      const token = next();
      if (token.text === close) {
        closing = token;
        break;
      }
      if (["]", "}", ")"].includes(token.text)) return fail(undefined, token.start);
      if (delimiters.has(token.text)) parts.push({ token, child: container(token) });
      else {
        parts.push({ token });
        comma ||= token.punctuation === "," && text[token.end] === " ";
      }
    }
    let index = 0;
    const peek = () => parts[index]?.token.text;
    const punctuation = () => parts[index]?.token.punctuation;
    const space = () => {
      if (!peek()?.startsWith(" ")) return false;
      index++;
      return true;
    };
    const error = (hint?: string, part = parts[index]) => fail(hint, part?.token.start ?? closing.start);
    const pairHint = (key: string, separator: Token, map: boolean): string => {
      const start = separator.end + (separator.punctuation === ":" && source[separator.end] === " " ? 1 : 0);
      const padding = parts.find(part => part.token.start === separator.end && part.token.text.startsWith(" "));
      const boundary = parts.find(part => part.token.start >= (padding?.token.end ?? start) &&
        (comma ? part.token.punctuation === "," : part.token.text.startsWith(" ") && part.token.end > start));
      const raw = source.slice(start, boundary?.token.start ?? closing.start);
      const value = !raw || raw.includes("\n") || [...raw].length > 20 ? "…" : raw;
      return map ? "use `{" + key + ": " + value + "}` or `(" + key + "=" + value + ")`"
        : "use `" + key + "=" + value + "`";
    };
    const word = (): Token => {
      const part = parts[index];
      if (!part || part.child || part.token.punctuation || part.token.text.startsWith(" ")) return error();
      index++;
      return part.token;
    };
    const entry = (): BracketedValue => {
      const part = parts[index];
      if (part?.child) {
        index++;
        return part.child;
      }
      if (punctuation() === ":") return error(close === "]" ? listColonHint : close === ")" ? argumentColonHint : mapColonHint);
      const first = word();
      if (!comma || first.text.startsWith('"')) return first;
      let end = first.end;
      while (index < parts.length && punctuation() !== ",") {
        if (punctuation() === ":") {
          return error(close === "]" ? listColonHint : close === ")" ? argumentColonHint : mapValueColonHint);
        }
        if (punctuation() === "=") return error(close === "}" ? missingCommaSpaceHint : undefined);
        if (parts[index].child || peek()?.startsWith('"')) return error();
        if (!space()) end = word().end;
      }
      return { start: first.start, end, text: text.slice(first.start, end) };
    };
    const items: BracketedValue[] = [];
    const map = new Map<string, BracketedValue>();
    const args: Arguments["entries"] = [];
    let named = false;
    space();
    while (index < parts.length) {
      if (punctuation() === ",") return error(emptyEntryHint);
      if (close === "]") {
        items.push(entry());
        if (punctuation() === ":") return error(listColonHint);
      } else if (close === ")") {
        const indexBefore = index;
        const name = parts[index];
        const next = index + (parts[index + 1]?.token.text.startsWith(" ") ? 2 : 1);
        const separator = parts[next]?.token.punctuation;
        if (separator === ":" && !name.child && !name.token.punctuation)
          return error(pairHint(name.token.text, parts[next].token, false));
        if (!name.child && separator === "=") {
          if (name.token.punctuation === "=") return error("expected an argument key before the separator");
          index = next + 1;
          if (next !== indexBefore + 1 || space()) return error(spacedEqualsHint);
          const key = name.token.text.startsWith('"') ? parseJson(name.token.text) as string : name.token.text;
          args.push({ key, value: entry() });
          named = true;
        } else {
          if (named) return error("positional argument after a named argument");
          args.push({ value: entry() });
          if (punctuation() === ":") return error(argumentColonHint);
        }
      } else {
        if (punctuation() === ":" || punctuation() === "=") return error(missingMapKeyHint);
        const name = word();
        const key: unknown = name.text.startsWith('"') ? parseJson(name.text) : name.text;
        if (typeof key !== "string" || map.has(key)) return error(undefined, { token: name });
        space();
        if (punctuation() !== ":") {
          if (punctuation() === "=") return error(pairHint(name.text, parts[index].token, true), { token: name });
          if (peek() === ":" || map.size === 0) return error(mapColonHint, { token: name });
          return error(mapValueSpaceHint, { token: name });
        }
        index++;
        const separated = space();
        if (index === parts.length || punctuation() === ",") return error(missingMapValueHint);
        if (!separated) return error(pairHint(name.text, parts[index - 1].token, true), { token: name });
        map.set(key, entry());
      }
      const last = parts[index - 1]?.token.text;
      const gap = space();
      if (index === parts.length) break;
      if (punctuation() === "," && index + 1 === parts.length) return error(trailingCommaHint);
      if (comma) {
        if (punctuation() !== ",") return error(close === "}" ? missingCommaSpaceHint : undefined);
        index++;
        if (!space()) return error();
        if (index === parts.length) return error(trailingCommaHint);
      } else if (!gap) {
        const missingCommaSpace = close === "}" && (punctuation() === ":" || punctuation() === "=") &&
          last && !last.startsWith('"') && last.includes(",");
        return error(missingCommaSpace ? missingCommaSpaceHint : undefined);
      }
    }
    return close === "]" ? items : close === ")" ? new Arguments(args) : map;
  };
  const open = next();
  if (!delimiters.has(open.text)) return fail(undefined, open.start);
  const result = container(open);
  if (offset !== text.length) return fail();
  return result;
}

/** Find the end of one bracketed token without interpreting its contents. */
export function bracketedEnd(text: string, start = 0): number | undefined {
  if (!delimiters.has(text[start])) return;
  const stack: string[] = [];
  const tokens = /"(?:[^"\\\x00-\x1f\x7f]|\\(?:["\\/bfnrt]|u[0-9a-fA-F]{4}))*"|["[\]{}()\r]/g;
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

const bracketString = (value: string): string => stringifyJson(value).replaceAll("\x7f", "\\u007f");

export function printBracketed(value: Json, commaLists = false): string {
  if (Array.isArray(value)) return "[" + value.map(item => printBracketed(item, commaLists)).join(commaLists ? ", " : " ") + "]";
  if (value instanceof Map) {
    const entries = [...value].map(([key, child]) =>
      (!key.startsWith("#") && bareWord.test(key) ? key : bracketString(key)) + ": " + printBracketed(child, commaLists));
    return "{" + entries.join(", ") + "}";
  }
  if (typeof value !== "string") return stringifyJson(value);
  const bare = !value.startsWith("#") && bareWord.test(value) && !numberPattern.test(value) &&
    !/^-?0[0-9]/.test(value) && !["true", "false", "null"].includes(value);
  return bare ? value : bracketString(value);
}
