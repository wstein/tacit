import { stringifyJson, type Json } from "./codec.js";
import { Encoder, keyToken } from "./encoder.js";
import { bracketedContainer, headerLine, scan, tableHeader, type Line } from "./lexer.js";
import { assignmentPairs, bareAssignmentKey, bareMapKey, positionalSplit, splitKey, validJson } from "./parser.js";
import { Resolver } from "./schema.js";
import { localSchema } from "./validate.js";

export interface Completion {
  label: string;
  text: string;
  start: number;
  end: number;
}

interface Span { text: string; start: number; end: number }

/** Unlike the decoder, accept an unfinished quoted token at the caret. */
function spans(text: string, gap: number): Span[] {
  const tokens: Span[] = [];
  let quoted = false;
  let start = 0;
  for (let i = 0; i < text.length; i++) {
    if (quoted && text[i] === "\\") { i++; continue; }
    if (text[i] === '"') quoted = !quoted;
    if (quoted || text[i] !== " ") continue;
    let end = i + 1;
    while (text[end] === " ") end++;
    if (end - i >= gap) {
      tokens.push({ text: text.slice(start, i), start, end: i });
      start = end;
    }
    i = end - 1;
  }
  tokens.push({ text: text.slice(start), start, end: text.length });
  return tokens;
}

const member = /^("(?:[^"\\]|\\.)*"|[^" ]+?):?[ ]+(.*)$/;
const assignment = /^("(?:[^"\\]|\\.)*"|[^"= ]+)=(.*)$/;
const name = (token: string): string => token.startsWith('"') ? JSON.parse(token) as string : token;

export function complete(
  input: string, cursor: number, root: Json, options: { tables?: boolean; positional?: boolean } = {},
): Completion[] {
  if (!Number.isInteger(cursor) || cursor < 0 || cursor > input.length) return [];
  const lineStart = cursor === 0 ? 0 : input.lastIndexOf("\n", cursor - 1) + 1;
  const lineEnd = input.indexOf("\n", cursor);
  const raw = input.slice(lineStart, lineEnd < 0 ? input.length : lineEnd).replace(/\r$/, "");
  const prefix = raw.match(/^ *(?:- )?/)![0];
  const body = raw.slice(prefix.length);
  const base = lineStart + prefix.length;
  const caret = cursor - base;
  if (caret < 0 || body.startsWith("#") || /^\$schema(?:[: ]|$)/.test(body)) return [];
  const lines = lineStart ? scan(input.slice(0, lineStart - 1)) : [];
  const header = headerLine(lines);

  const dereference = (node: Json | undefined) => {
    const seen = new Set<Json>();
    while (node instanceof Map) {
      const ref = node.get("$ref");
      if (typeof ref !== "string") return node;
      if (seen.has(node)) return;
      seen.add(node);
      node = localSchema(root, ref);
    }
  };
  const fields = (node: Json | undefined) => {
    const properties = dereference(node)?.get("properties");
    return properties instanceof Map ? properties : undefined;
  };
  const object = (node: Json | undefined) => {
    const rule = dereference(node);
    return rule && !rule.has("properties") && rule.has("items") ? dereference(rule.get("items")) : rule;
  };
  const parseMember = (line: Line, text: string) => {
    try { return splitKey({ ...line, text }); } catch { return; }
  };

  const stack: { indent: number; rule?: Json; firstChild?: string; used?: Set<string> }[] =
    [{ indent: -1, rule: root, used: new Set() }];
  const popTo = (indent: number) => {
    while (stack.at(-1)!.indent >= indent) stack.pop();
  };
  for (const line of lines) {
    if (!line.text || line === header) continue;
    popTo(line.indent);
    const parentEntry = stack.at(-1)!;
    const parent = object(parentEntry.rule);
    if (dereference(parentEntry.rule)?.has("items")) {
      parentEntry.firstChild ??= line.text;
      if (tableHeader(parentEntry.firstChild)) {
        stack.push({ indent: line.indent, rule: parent, used: new Set() });
        continue;
      }
    }
    if (line.text === "-") {
      stack.push({ indent: line.indent, rule: parent, used: new Set() });
      continue;
    }
    const marked = line.text.startsWith("- ");
    const text = line.text.replace(/^- /, "");
    if (marked) stack.push({ indent: line.indent, rule: parent, used: new Set() });
    const scope = stack.at(-1)!;
    const assignments = assignmentPairs(text, 1);
    if (assignments) {
      const keys = assignments.map(([key]) => key);
      for (const key of keys) scope.used?.add(key);
      if (!marked) stack.push({ indent: line.indent, rule: parent, used: new Set(keys) });
      continue;
    }
    const parsed = parseMember(line, text);
    if (!parsed) {
      if (!marked) stack.push({ indent: line.indent });
      continue;
    }
    const [key, value] = parsed;
    scope.used?.add(key);
    const field = fields(parent)?.get(key);
    const fieldShape = dereference(field);
    const named = value === undefined ? undefined : assignmentPairs(value, 1);
    const positional = fieldShape?.get("x-tacit-positional");
    const hasContinuation = value === undefined || named || positional !== undefined;
    const used = new Set(named?.map(([key]) => key));
    if (value && !named && Array.isArray(positional) &&
        positional.every(key => typeof key === "string") &&
        !bracketedContainer(value) && !(value.startsWith('"') && validJson(value)) &&
        !fields(field)?.has(bareMapKey(value.split(" ", 1)[0]))) {
      try {
        const split = positionalSplit(value, line.number, true);
        if (split && split[0].length <= positional.length) {
          for (const key of positional.slice(0, split[0].length)) used.add(key);
          for (const [key] of split[1]) used.add(key);
        }
      } catch {
        // Keep completion available while a header is incomplete.
      }
    }
    if (!marked || hasContinuation) {
      stack.push({ indent: line.indent + (marked ? 2 : 0), rule: hasContinuation ? field : undefined, used: fieldShape?.has("items") ? undefined : used });
    }
  }

  const indent = /^ */.exec(prefix)![0].length;
  popTo(indent);
  const entry = stack.at(-1)!;
  const parent = dereference(entry.rule);
  const used = entry.used;
  const context = object(parent);
  const properties = fields(context);
  if (!properties?.size) return [];

  const keySuggestions = (properties: Map<string, Json>, slot: Span, offset: number, delimiter: string, used = new Set<string>()) => {
    const partial = slot.text.slice(0, caret - offset - slot.start);
    return [...properties.keys()].filter(key => !used.has(key) &&
      (key.startsWith(partial) || key.startsWith(partial.replace(/^"/, "")) || keyToken(key).startsWith(partial)))
      .slice(0, 12).map(key => ({
        label: key,
        text: (partial.startsWith('"') || delimiter === "=" && !bareAssignmentKey(key)
          ? JSON.stringify(key) : keyToken(key)) +
          (/[ :]/.test(body[offset + slot.end] ?? "") && delimiter !== "=" ? "" : delimiter),
        start: base + offset + slot.start, end: base + offset + slot.end,
      }));
  };
  const valueSuggestions = (rule: Json | undefined, slot: Span, offset: number, layout: "plain" | "token" | "cell") => {
    const resolved = dereference(rule);
    if (!resolved) return [];
    const enumeration = resolved.get("enum");
    const type = resolved.get("type");
    const types = Array.isArray(type) ? type : [type];
    const choices = resolved.has("const") ? [resolved.get("const")!] : Array.isArray(enumeration) ? enumeration
      : [...(types.includes("boolean") ? [true, false] : []), ...(types.includes("null") ? [null] : [])];
    const partial = slot.text.slice(0, caret - offset - slot.start);
    const resolver = new Resolver(resolved);
    const encoder = new Encoder(resolver, {});
    return choices.flatMap(choice => {
      if (choice instanceof Map || Array.isArray(choice)) return [];
      const label = stringifyJson(choice);
      let text: string;
      try { text = encoder.token(choice, resolver.resolve(resolver.root), layout === "cell", true); }
      catch { return []; }
      if (typeof choice === "string" && (layout === "token" && /[ =]/.test(choice) ||
          layout === "cell" && / {2,}/.test(choice))) text = label;
      const matches = text.startsWith(partial) || label.startsWith(partial) ||
        typeof choice === "string" && choice.startsWith(partial);
      if (text.includes("\n") || !matches) return [];
      return [{ label, text, start: base + offset + slot.start, end: base + offset + slot.end }];
    }).slice(0, 12);
  };
  const activeSlot = (tokens: Span[], offset: number) =>
    tokens.findIndex(token => token.start <= caret - offset && caret - offset <= token.end);

  const packed = (tokens: Span[], index: number, offset: number, props: Map<string, Json>, reserved: Iterable<string> = []) => {
    if (index < 0) return [];
    const slot = tokens[index];
    const pair = assignment.exec(slot.text);
    const used = new Set(reserved);
    for (const [i, token] of tokens.entries()) {
      if (i === index) continue;
      const parsed = assignmentPairs(token.text, 1);
      if (parsed) used.add(parsed[0][0]);
    }
    if (pair) {
      const separator = pair[1].length;
      if (caret - offset - slot.start > separator) {
        try {
          return valueSuggestions(props.get(name(pair[1])),
            { ...slot, start: slot.start + separator + 1, text: pair[2] }, offset, "token");
        } catch { return []; }
      }
      return keySuggestions(props, { ...slot, end: slot.start + separator + 1, text: pair[1] }, offset, "=", used);
    }
    return keySuggestions(props, slot, offset, "=", used);
  };

  // At an array's own indentation, the first sibling can declare table columns.
  if (!prefix.endsWith("- ") && parent?.has("items")) {
    let first: string | undefined;
    let extended = false;
    for (let i = lines.length - 1; i >= 0; i--) {
      const line = lines[i];
      if (!line.text || line === header) continue;
      if (line.indent < indent) break;
      if (line.indent === indent) first = line.text;
      else extended = true;
    }
    if (first && tableHeader(first)) {
      const columns = spans(first, 2).map(slot => slot.text);
      const next = lineEnd < 0 ? undefined : /^( *)(?![ #\t\r\n])\S/m.exec(input.slice(lineEnd + 1));
      const gap = extended || (next && next[1].length > indent) ? 1 : 2;
      const tokens = spans(body, gap);
      const index = activeSlot(tokens, 0);
      if (index < 0 || index >= columns.length) return [];
      try { return valueSuggestions(properties.get(name(columns[index])), tokens[index], 0, gap === 1 ? "token" : "cell"); }
      catch { return []; }
    }
    if (!first && (tableHeader(body) || options.tables && / {2,}/.test(body))) {
      const tokens = spans(body, 2);
      const index = activeSlot(tokens, 0);
      if (index >= 0) return keySuggestions(properties, tokens[index], 0, "  ",
        new Set(tokens.filter((_, i) => i !== index).map(token => token.text)));
    }
  }

  const tokens = spans(body, 1);
  if (assignment.test(tokens[0].text)) return packed(tokens, activeSlot(tokens, 0), 0, properties, used);

  const match = member.exec(body);
  if (match) {
    const [, token, remainder] = match;
    const offset = body.length - remainder.length;
    if (caret < offset) {
      return keySuggestions(properties, { text: token, start: 0, end: token.length }, 0, " ", used);
    }
    let key: string;
    try { key = token.startsWith('"') ? name(token) : token.length > 1 ? token.replace(/:$/, "") : token; }
    catch { return []; }
    const rule = properties.get(key);
    const children = fields(rule);
    if (children?.size) {
      const values = spans(remainder, 1);
      const index = activeSlot(values, offset);
      if (index < 0) return [];
      const positional = dereference(rule)?.get("x-tacit-positional");
      const namedAt = values.findIndex(value => assignment.test(value.text));
      const firstValue = values[0].text;
      const firstKey = firstValue.replace(/:$/, "");
      if (namedAt === 0 || (firstValue && children.has(firstKey))) {
        return packed(values, index, offset, children);
      }
      if (Array.isArray(positional) && positional.every(field => typeof field === "string") &&
          (firstValue || options.positional)) {
        const reserved = positional.slice(0, namedAt < 0 ? positional.length : namedAt) as string[];
        if (index >= positional.length || (namedAt >= 0 && index >= namedAt)) {
          return packed(values, index, offset, children, reserved);
        }
        return valueSuggestions(children.get(positional[index] as string), values[index], offset, "token");
      }
      return packed(values, index, offset, children);
    }
    return valueSuggestions(rule, { text: remainder, start: 0, end: remainder.length }, offset, "plain");
  }
  return keySuggestions(properties, { text: body, start: 0, end: body.length }, 0, " ", used);
}
