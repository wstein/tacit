import { encode, stringifyJson, type Json } from "./codec.js";
import { keyToken } from "./encoder.js";
import { assignmentPairs, headerLine, scan, splitKey } from "./syntax.js";
import { localSchema } from "./validate.js";

export interface Completion {
  label: string;
  text: string;
  start: number;
  end: number;
}

export function complete(input: string, cursor: number, root: Json): Completion[] {
  if (!Number.isInteger(cursor) || cursor < 0 || cursor > input.length ||
      (cursor < input.length && input[cursor] !== "\n")) return [];
  const lines = scan(input.slice(0, cursor));
  const current = lines.pop()!;
  const prefix = input.slice(current.start, cursor).match(/^ *(?:- )?/)![0];
  const body = input.slice(current.start + prefix.length, cursor);
  if (current.comment || /^\$schema(?:[: ]|$)/.test(body) || assignmentPairs(body, 1)) return [];

  const dereference = (node: Json | undefined): Json | undefined => {
    const seen = new Set<Json>();
    while (node instanceof Map) {
      const ref = node.get("$ref");
      if (typeof ref !== "string") break;
      if (seen.has(node)) return;
      seen.add(node);
      node = localSchema(root, ref);
    }
    return node;
  };
  const field = (node: Json | undefined, key: string) => {
    const resolved = dereference(node);
    const properties = resolved instanceof Map ? resolved.get("properties") : undefined;
    return properties instanceof Map ? properties.get(key) : undefined;
  };
  const object = (node: Json | undefined) => {
    const resolved = dereference(node);
    return resolved instanceof Map && !resolved.has("properties") && resolved.has("items") ? dereference(resolved.get("items")) : resolved;
  };

  const stack: { indent: number; rule?: Json }[] = [{ indent: -1, rule: root }];
  const header = headerLine(lines);
  for (const line of lines) {
    if (!line.text || line === header) continue;
    while (stack.at(-1)!.indent >= line.indent) stack.pop();
    const parent = object(stack.at(-1)!.rule);
    if (line.text === "-") {
      stack.push({ indent: line.indent, rule: parent });
    } else {
      const marked = line.text.startsWith("- ");
      const text = line.text.replace(/^- /, "");
      try {
        const [key, value] = splitKey({ ...line, text });
        if (marked) stack.push({ indent: line.indent, rule: parent });
        if (!marked || value === undefined) {
          stack.push({ indent: line.indent + (marked ? 2 : 0), rule: value === undefined ? field(parent, key) : undefined });
        }
      } catch {
        stack.push({ indent: line.indent });
      }
    }
  }

  const indent = /^ */.exec(prefix)![0].length;
  while (stack.at(-1)!.indent >= indent) stack.pop();
  const context = object(stack.at(-1)!.rule);
  if (!(context instanceof Map)) return [];
  const start = current.start + prefix.length;
  const value = /^("(?:[^"\\]|\\.)*"|[^" ]+?):?[ ]+(.*)$/.exec(body);
  if (value) {
    const [, token, partial] = value;
    let key: string;
    try { key = splitKey({ ...current, text: token })[0]; } catch { return []; }
    const rule = field(context, key);
    const resolved = dereference(rule);
    if (!(resolved instanceof Map)) return [];
    const choices = resolved.has("const") ? [resolved.get("const")!] : resolved.get("enum");
    if (!Array.isArray(choices)) return [];
    return choices.flatMap(choice => {
      if (choice instanceof Map || Array.isArray(choice)) return [];
      const label = stringifyJson(choice);
      let text: string;
      try { text = encode(choice, resolved).trimEnd(); } catch { return []; }
      if (text.includes("\n") || !(text.startsWith(partial) || label.startsWith(partial))) return [];
      return [{ label, text, start: cursor - partial.length, end: cursor }];
    }).slice(0, 12);
  }
  const properties = context.get("properties");
  if (!(properties instanceof Map)) return [];
  return [...properties.keys()].filter(key => key.startsWith(body) || keyToken(key).startsWith(body))
    .slice(0, 12).map(key => ({ label: key, text: keyToken(key) + " ", start, end: cursor }));
}
