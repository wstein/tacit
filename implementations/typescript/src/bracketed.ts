import { JsonNumber, jsonContainerAt, numberPattern, parseJson, stringifyJson, type Json } from "./json.js";

const tokenPattern = / +|"(?:[^"\\\x00-\x1f]|\\.)*"|[\[\]{}=]|[^\s"\[\]{},:=\x00-\x1f\x7f]+/y;
const bareWord = /^[^\s"\[\]{},:=\x00-\x1f\x7f]+$/;

type Container = "list" | "map";

const flowMapStart = /^\{ *[A-Za-z_][A-Za-z0-9_-]*: /;
const flowMapPunctuation = /"(?:[^"\\]|\\.)*"|[,"]/g;
const flowMapHint = "This looks like a YAML flow map. Use space-separated key=value pairs or strict JSON.";

function looksLikeFlowMap(text: string): boolean {
  if (!text.endsWith("}") || !flowMapStart.test(text)) return false;
  for (const [token] of text.matchAll(flowMapPunctuation)) {
    if (token === ",") return true;
    if (token === '"') return false;
  }
  return false;
}

export function parseBracketed(text: string): Json {
  const pattern = new RegExp(tokenPattern);
  let offset = 0;
  let token: string | undefined;
  let tokenStart = 0;
  const fail = (hint?: string): never => {
    const codePointOffset = [...text.slice(0, offset)].length;
    const suggestion = hint && looksLikeFlowMap(text) ? `. ${flowMapHint}` : "";
    throw new Error(`invalid bracketed Tacit at offset ${codePointOffset} of the bracketed value${hint ? `: ${hint}` : ""}${suggestion}`);
  };
  const advance = (container?: Container) => {
    tokenStart = offset;
    pattern.lastIndex = offset;
    token = pattern.exec(text)?.[0];
    if (!token && offset < text.length) {
      if (text[offset] === ",") fail("separate entries with spaces");
      if (text[offset] === ":") {
        fail(container === "list"
          ? "Quote values containing a colon, such as URLs"
          : "separate map keys and values with = or a space. Quote keys and values containing a colon");
      }
      fail();
    }
    offset = pattern.lastIndex || offset;
  };
  const space = (container: Container) => {
    const found = token?.startsWith(" ") ?? false;
    if (found) advance(container);
    return found;
  };
  const word = (container?: Container): string => {
    if (token === undefined || !(token.startsWith('"') || bareWord.test(token))) return fail();
    const current = token;
    advance(container);
    return current;
  };
  const is = (expected: string) => token === expected;
  const value = (parent?: Container): Json => {
    if (token === "[" || token === "{") {
      const json = jsonContainerAt(text, tokenStart);
      if (json) {
        offset = json.end;
        advance(parent);
        return json.value;
      }
    }
    if (token === "[") {
      advance("list");
      space("list");
      const items: Json[] = [];
      while (!is("]")) {
        items.push(value("list"));
        if (!space("list") && !is("]")) fail();
      }
      advance(parent);
      return items;
    }
    if (token === "{") {
      advance("map");
      space("map");
      const entries = new Map<string, Json>();
      let style: "equals" | "space" | undefined;
      while (!is("}")) {
        const name = word("map");
        const key = name.startsWith('"') ? parseJson(name) as string : name;
        const separator = is("=") ? "equals" : "space";
        if ((style && style !== separator) || entries.has(key)) fail();
        style = separator;
        if (separator === "equals") advance("map");
        else if (!space("map")) fail();
        entries.set(key, value("map"));
        if (!space("map") && !is("}")) fail();
      }
      advance(parent);
      return entries;
    }
    const current = word(parent);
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
