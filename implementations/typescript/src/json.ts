export const numberPattern = /^-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?$/;

export class JsonNumber {
  readonly source: string;

  constructor(source: string) {
    this.source = source;
    if (!numberPattern.test(source) || source.endsWith("\n")) {
      throw new SyntaxError("Invalid JSON number");
    }
  }

  get integral(): boolean {
    const [mantissa, exponent = "0"] = this.source.toLowerCase().split("e");
    const fraction = mantissa.split(".")[1] ?? "";
    const digits = mantissa.replace(/[-.]/g, "");
    if (!/[1-9]/.test(digits)) return true;
    const trailingZeros = digits.length - digits.replace(/0+$/, "").length;
    return BigInt(exponent) >= BigInt(fraction.length - trailingZeros);
  }
}

export type Json = null | boolean | string | JsonNumber | Json[] | JsonObject;
export type JsonObject = Map<string, Json>;

export function quotedLength(text: string, start = 0): number {
  for (let i = start + 1; i < text.length; i++) {
    if (text[i] === '"') return i - start + 1;
    if (text[i] === "\\") i++;
  }
  throw new SyntaxError("Unterminated string");
}

function unicodeString(value: string): string {
  if (!value.isWellFormed()) throw new SyntaxError("unpaired Unicode surrogate");
  return value;
}

interface JsonPrefix { value: Json; end: number }

function parseJsonPrefix(text: string, start: number, allowUnpairedSurrogates = false): JsonPrefix {
  let index = start;
  const skipSpace = () => { while (/[ \t\r\n]/.test(text[index] ?? "")) index++; };
  const consume = (token: string) => {
    skipSpace();
    if (!text.startsWith(token, index)) return false;
    index += token.length;
    return true;
  };
  const fail = (): never => { throw new SyntaxError(`Invalid JSON at offset ${index}`); };
  const string = (): string => {
    const length = quotedLength(text, index);
    const value = JSON.parse(text.slice(index, index + length)) as string;
    index += length;
    return allowUnpairedSurrogates ? value : unicodeString(value);
  };
  function value(): Json {
    skipSpace();
    if (text[index] === '"') return string();
    if (consume("{")) {
      const result: JsonObject = new Map();
      if (consume("}")) return result;
      do {
        skipSpace();
        if (text[index] !== '"') fail();
        const key = string();
        if (result.has(key) || !consume(":")) fail();
        result.set(key, value());
      } while (consume(","));
      if (!consume("}")) fail();
      return result;
    }
    if (consume("[")) {
      const result: Json[] = [];
      if (consume("]")) return result;
      do { result.push(value()); } while (consume(","));
      if (!consume("]")) fail();
      return result;
    }
    if (consume("null")) return null;
    if (consume("true")) return true;
    if (consume("false")) return false;
    const match = /-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?/y;
    match.lastIndex = index;
    const token = match.exec(text);
    if (!token) return fail();
    index = match.lastIndex;
    return new JsonNumber(token[0]);
  }
  const parsed = value();
  return { value: parsed, end: index };
}

export function parseJson(text: string): Json {
  return parseDocument(text, false);
}

// Documentation must be able to display malformed Unicode in fixtures.
export function parseJsonForDisplay(text: string): Json {
  return parseDocument(text, true);
}

function parseDocument(text: string, allowUnpairedSurrogates: boolean): Json {
  const { value, end } = parseJsonPrefix(text, 0, allowUnpairedSurrogates);
  const rest = /^[ \t\r\n]*/.exec(text.slice(end))![0].length;
  if (end + rest !== text.length) throw new SyntaxError(`Invalid JSON at offset ${end + rest}`);
  return value;
}

/** Find a strict JSON array or object at a Tacit token boundary. */
export function jsonContainerAt(text: string, start = 0): JsonPrefix | undefined {
  if (text[start] !== "[" && text[start] !== "{") return;
  try { return parseJsonPrefix(text, start); }
  catch (error) {
    if (!(error instanceof SyntaxError)) throw error;
  }
}

export function stringifyJson(value: Json, indent = 0): string {
  return renderJson(value, indent, false);
}

export function stringifyJsonForDisplay(value: Json, indent = 0): string {
  return renderJson(value, indent, true);
}

function renderJson(value: Json, indent: number, allowUnpairedSurrogates: boolean): string {
  function quoted(text: string): string {
    if (!allowUnpairedSurrogates) return JSON.stringify(unicodeString(text));
    return JSON.stringify(text).replace(/(?! )[\p{Cc}\p{Cf}\p{White_Space}\p{Default_Ignorable_Code_Point}]/gu,
      character => character.split("").map(unit => "\\u" + unit.charCodeAt(0).toString(16).padStart(4, "0")).join(""));
  }
  function write(node: Json, level: number): string {
    if (node instanceof JsonNumber) return node.source;
    if (!(node instanceof Map) && !Array.isArray(node)) {
      return typeof node === "string" ? quoted(node) : JSON.stringify(node);
    }
    const items = node instanceof Map
      ? [...node].map(([key, child]) => quoted(key) + (indent ? ": " : ":") + write(child, level + 1))
      : node.map(child => write(child, level + 1));
    const [open, close] = node instanceof Map ? "{}" : "[]";
    if (!indent || !items.length) return open + items.join(",") + close;
    const padding = " ".repeat(indent * (level + 1));
    return open + "\n" + padding + items.join(",\n" + padding) + "\n" + " ".repeat(indent * level) + close;
  }
  return write(value, 0);
}
