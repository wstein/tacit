import { JsonNumber, numberPattern, parseJson, stringifyJson, type Json } from "./json.js";

const tokenPattern = / +|"(?:[^"\\\x00-\x1f]|\\.)*"|[\[\]{}=]|[^\s"\[\]{},:=\x00-\x1f\x7f]+/y;
const bareWord = /^[^\s"\[\]{},:=\x00-\x1f\x7f]+$/;

export function parseBracketed(text: string): Json {
  const pattern = new RegExp(tokenPattern);
  let offset = 0;
  let token: string | undefined;
  const fail = (hint?: string): never => {
    throw new Error(`invalid bracketed Tacit at offset ${offset}${hint ? `: ${hint}` : ""}`);
  };
  const advance = () => {
    pattern.lastIndex = offset;
    token = pattern.exec(text)?.[0];
    if (!token && offset < text.length) {
      if (text[offset] === ",") fail("separate entries with spaces");
      if (text[offset] === ":") fail("separate map keys and values with = or a space. Quote keys and values containing a colon");
      fail();
    }
    offset = pattern.lastIndex || offset;
  };
  const space = () => {
    const found = token?.startsWith(" ") ?? false;
    if (found) advance();
    return found;
  };
  const word = (): string => {
    if (token === undefined || !(token.startsWith('"') || bareWord.test(token))) return fail();
    const current = token;
    advance();
    return current;
  };
  const is = (expected: string) => token === expected;
  const value = (): Json => {
    if (token === "[") {
      advance();
      space();
      const items: Json[] = [];
      while (!is("]")) {
        items.push(value());
        if (!space() && !is("]")) fail();
      }
      advance();
      return items;
    }
    if (token === "{") {
      advance();
      space();
      const entries = new Map<string, Json>();
      let style: "equals" | "space" | undefined;
      while (!is("}")) {
        const name = word();
        const key = name.startsWith('"') ? parseJson(name) as string : name;
        const separator = is("=") ? "equals" : "space";
        if ((style && style !== separator) || entries.has(key)) fail();
        style = separator;
        if (separator === "equals") advance();
        else if (!space()) fail();
        entries.set(key, value());
        if (!space() && !is("}")) fail();
      }
      advance();
      return entries;
    }
    const current = word();
    if (current.startsWith('"')) return parseJson(current);
    if (current === "true" || current === "false") return current === "true";
    if (current === "null") return null;
    return numberPattern.test(current) ? new JsonNumber(current) : current;
  };
  advance();
  const result = value();
  if (token !== undefined) fail();
  return result;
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
