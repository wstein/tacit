import { eastAsianWidth } from "get-east-asian-width";
import { JsonNumber, type Json, type JsonObject } from "./json.js";
import { stringifyJson } from "./json.js";
import { allows, container, emptyType, only, Resolver, type Effective } from "./schema.js";
import { assignmentPairs, bareAssignmentKey, canWrapList, compact, jsonContainer, literal, marker, simpleListSchema, simpleListWord, tableHeader, TacitError, validJson } from "./syntax.js";

export interface EncodeOptions {
  tables?: boolean;
  compact?: boolean;
  markers?: boolean;
  inlineLists?: boolean;
  inlineMaps?: boolean;
  listWidth?: number;
  comments?: boolean;
  schemaRef?: string;
}

type Form = { inline: string } | { block: string[] };
const pad = (indent: number) => " ".repeat(indent);
const scalar = (value: Json) => !(value instanceof Map || Array.isArray(value));
const control = /[\x00-\x1f\x7f]/;
const segmenter = new Intl.Segmenter(undefined, { granularity: "grapheme" });

export function displayWidth(text: string): number {
  let width = 0;
  for (const { segment } of segmenter.segment(text)) {
    if (/^[\p{M}\p{Cf}]+$/u.test(segment)) continue;
    const emoji = /\p{Emoji_Presentation}|\uFE0F|\u20E3/u.test(segment) && !segment.includes("\uFE0E");
    const base = [...segment].find(char => !/[\p{M}\p{Cf}]/u.test(char));
    width += emoji ? 2 : base ? eastAsianWidth(base.codePointAt(0)!) : 0;
  }
  return width;
}

function keyToken(key: string): string {
  return !key || /\s/.test(key) || control.test(key) || key.startsWith('"') || key.startsWith("#") ||
    key === "-" || assignmentPairs(key, 1) || (key.length > 1 && key.endsWith(":")) ? JSON.stringify(key) : key;
}

function blockString(text: string): string[] | undefined {
  const lines = text.split("\n");
  if (lines.length < 2 || text !== text.trim() || /^ *#/.test(lines.at(-1)!)) return;
  if (lines.some(line => /[ \t]$|[\x00-\x08\x0b-\x1f\x7f]|^ *\t/.test(line))) return;
  return lines;
}

export class Encoder {
  constructor(private readonly resolver: Resolver, private readonly options: EncodeOptions) {
    const width = options.listWidth;
    if (width !== undefined && (!Number.isSafeInteger(width) || width < 1)) {
      throw new TacitError("list width must be a positive integer");
    }
  }

  encode(data: Json): string {
    const schema = this.resolver.resolve(this.resolver.root);
    const form = this.value(data, schema, 0, true);
    let lines: string[];
    if ("inline" in form) {
      const rawString = typeof data === "string" && !form.inline.startsWith('"');
      lines = [rawString && (container(schema) || form.inline.startsWith("#")) ? stringifyJson(data) : form.inline];
    } else {
      lines = form.block;
      if ((typeof data === "string" && lines[0]?.startsWith("#")) ||
          (lines.length === 1 && container(schema) && validJson(lines[0]))) lines = [stringifyJson(data)];
    }
    const header = [];
    const reference = this.options.schemaRef;
    if (reference !== undefined && !this.resolver.schemaKeyIsData()) {
      header.push("$schema " + (!reference || /\s/.test(reference) || reference.startsWith('"') ? JSON.stringify(reference) : reference));
    }
    const notes = this.notes(schema, 0, true);
    // Root annotations before data are also valid before a schema header.
    return [...notes, ...header, ...lines].join("\n") + "\n";
  }

  private value(v: Json, s: Effective, indent: number, annotate: boolean, pack = false): Form {
    if (v instanceof Map || Array.isArray(v)) {
      const kind = v instanceof Map ? "object" : "array";
      if (!allows(s, kind)) {
        if (!container(s)) throw new TacitError(`${kind} does not match schema type`);
        return { inline: stringifyJson(v) };
      }
      if (!(v instanceof Map ? v.size : v.length)) {
        return !this.options.compact && emptyType(s) === kind ? { block: [] } : { inline: stringifyJson(v) };
      }
      return { block: v instanceof Map ? this.object(v, s, indent, annotate, pack) : this.array(v, s, indent, annotate) };
    }
    const lines = typeof v === "string" && allows(s, "string") && !container(s) ? blockString(v) : undefined;
    if (lines) return { block: lines.map(line => line ? pad(indent) + line : "") };
    return { inline: this.token(v, s) };
  }

  private token(value: Json, s: Effective, cell = false, first = cell): string {
    if (typeof value === "string") {
      const quote = !allows(s, "string") || !value || value !== value.trim() || value.startsWith('"') ||
        marker(value) || control.test(value) || (cell && value.includes(this.options.compact ? " " : "  ")) ||
        (first && value.startsWith("#")) || literal(value, s) || (jsonContainer(value) && container(s)) ||
        (allows(s, "object") && assignmentPairs(value, 2));
      return quote ? JSON.stringify(value) : value;
    }
    const kind = value === null ? "null" : value instanceof JsonNumber
      ? value.integral ? "integer" : "number"
      : "boolean";
    if (!scalar(value) || !allows(s, kind)) throw new TacitError(`value ${stringifyJson(value)} does not match schema type`);
    return stringifyJson(value);
  }

  private notes(s: Effective, indent: number, annotate: boolean): string[] {
    if (!annotate || !this.options.comments) return [];
    return [s.title, s.description].flatMap(text => text?.trim()
      ? text.trim().split(/\r\n?|\n/).map(line => pad(indent) + (line.trimEnd() ? "# " + line.trimEnd() : "#"))
      : []);
  }

  private object(data: JsonObject, schema: Effective, indent: number, annotate: boolean, pack = false): string[] {
    const output: string[] = [];
    let pending: { assignment: string; ordinary: string }[] = [];
    const flush = () => {
      if (pending.length === 1) output.push(pending[0].ordinary);
      if (pending.length > 1) output.push(pad(indent) + pending.map(pair => pair.assignment).join(" "));
      pending = [];
    };
    for (const [index, [key, child]] of [...data].entries()) {
      const property = this.resolver.property(schema, key);
      let token = keyToken(key);
      if ((indent === 0 && key === "$schema" && !this.resolver.schemaKeyIsData()) ||
          (index === 0 && (literal(token, schema) || jsonContainer(token)))) token = JSON.stringify(key);
      const head = pad(indent) + token;
      const compactValue = this.simpleList(child, property, head) ?? this.simpleMap(child, property, annotate);
      const form = compactValue === undefined
        ? this.value(child, property, indent + 2, annotate)
        : { inline: compactValue };
      const lines = "inline" in form ? [head + " " + form.inline]
        : child instanceof Map ? this.objectMemberLines(head, form.block, indent) : [head, ...form.block];
      const notes = this.notes(property, indent, annotate);
      const canPack = (this.options.compact || (pack && this.options.inlineMaps)) && "inline" in form &&
        !notes.length && bareAssignmentKey(key) && !(indent === 0 && key === "$schema");
      const assignment = canPack ? this.mapToken(child, property)
        : undefined;
      if (assignment !== undefined) pending.push({ assignment: key + "=" + assignment, ordinary: lines[0] });
      else {
        flush();
        output.push(...notes, ...lines);
      }
    }
    flush();
    return output;
  }

  private objectMemberLines(head: string, block: string[], indent: number): string[] {
    if (this.options.compact && block.length > 1) {
      const first = block[0].slice(indent + 2);
      if (assignmentPairs(first, 2)) return [head + " " + first, ...block.slice(1)];
    }
    return [head, ...block];
  }

  private simpleList(value: Json, schema: Effective, head: string): string | undefined {
    if (!(this.options.inlineLists || this.options.compact) || !simpleListSchema(schema) || !Array.isArray(value) ||
        !value.length || !value.every(scalar)) return;
    const item = this.resolver.item(schema);
    if (container(item)) return;
    const words = value.map(child => {
      const token = this.token(child, item);
      return typeof child === "string" && !simpleListWord(token) ? stringifyJson(child) : token;
    });
    const text = words.join(" ");
    if (this.options.listWidth !== undefined && displayWidth(head + " " + text) > this.options.listWidth) return;
    if ((words.length > 1 || !text.startsWith('"')) && !literal(text, schema)) return text;
  }

  private simpleMap(value: Json, schema: Effective, annotate: boolean): string | undefined {
    if (!(this.options.inlineMaps || this.options.compact) || !allows(schema, "object") || !(value instanceof Map) || !value.size) return;
    const explicit = this.options.compact || !compact(schema) || [...value.keys()].some(key => !bareAssignmentKey(key));
    if (!compact(schema) && value.size < 2) return;
    const words: string[] = [];
    for (const [key, child] of value) {
      const property = this.resolver.property(schema, key);
      if (this.notes(property, 0, annotate).length) return;
      const token = this.mapToken(child, property);
      if (token === undefined) return;
      const name = bareAssignmentKey(key) ? key : stringifyJson(key);
      words.push(explicit ? name + "=" + token : name + " " + token);
    }
    return words.join(" ");
  }

  private mapToken(value: Json, schema: Effective): string | undefined {
    if (!scalar(value)) return;
    const token = this.token(value, schema);
    return typeof value === "string" && !simpleListWord(token) ? stringifyJson(value) : token;
  }

  private array(data: Json[], schema: Effective, indent: number, annotate: boolean): string[] {
    const item = this.resolver.item(schema);
    if (!allows(schema, "object")) {
      if (only(item, "object") && data.every((value): value is JsonObject => value instanceof Map && value.size > 0)) {
        if (this.options.tables && this.tableable(data, item, indent)) return this.table(data, item, indent, annotate);
        if (this.options.markers) return this.markedItems(data, item, indent, annotate);
        const groups = data.map((value, index) => {
          const lines = this.object(value, item, indent, annotate && index === 0, true);
          if (!this.options.compact || lines.length < 2 || !assignmentPairs(lines[0].slice(indent), 2)) return lines;
          return [lines[0], ...lines.slice(1).map(line => line ? "  " + line : line)];
        });
        const first = groups[0].find(line => !line.trimStart().startsWith("#"))!;
        if (!tableHeader(first.slice(indent))) return groups.flatMap((lines, index) => index ? ["", ...lines] : lines);
      } else if (only(item, "array")) {
        const cell = this.resolver.item(item);
        if (!container(cell) && data.every((value): value is Json[] => Array.isArray(value) && value.length > 0 && value.every(scalar))) {
          return this.rows(data.map(row => row.map(value => this.token(value, cell, true))), indent);
        }
      } else if (!only(item, "object") && data.every(scalar)) {
        const words = data.map(value => this.token(value, item, false, true));
        if (this.options.listWidth !== undefined && canWrapList(item) && words.every(simpleListWord)) {
          return this.wrappedList(words, indent, this.options.listWidth);
        }
        return words.map(word => pad(indent) + word);
      }
    }

    return this.markedItems(data, item, indent, annotate);
  }

  private markedItems(data: Json[], item: Effective, indent: number, annotate: boolean): string[] {
    return data.flatMap((value, index) => {
      const form = this.value(value, item, indent + 2, annotate && index === 0, true);
      if ("inline" in form) return [pad(indent) + "- " + form.inline];
      if (value instanceof Map && value.size && compact(item)) {
        const first = form.block.findIndex(line => !line.trimStart().startsWith("#"));
        const text = form.block[first].slice(indent + 2);
        // A standalone quoted key would look like a quoted string item.
        if (!(text.startsWith('"') && validJson(text) && first === form.block.length - 1)) {
          return [...form.block.slice(0, first), pad(indent) + "- " + text, ...form.block.slice(first + 1)];
        }
      }
      return [pad(indent) + "-", ...form.block];
    });
  }

  private tableable(data: JsonObject[], item: Effective, indent: number): boolean {
    const keys = [...data[0].keys()];
    return keys.length >= 2 &&
      keys.every(key => keyToken(key) === key && !(indent === 0 && key === "$schema" && !this.resolver.schemaKeyIsData())) &&
      data.every(row => row.size === keys.length && [...row].every(([key, value], index) =>
        key === keys[index] && scalar(value) && (typeof value === "string" || this.matches(value, this.resolver.property(item, key)))));
  }

  private matches(value: Json, schema: Effective): boolean {
    try { this.token(value, schema); return true; }
    catch (error) {
      if (error instanceof TacitError) return false;
      throw error;
    }
  }

  private table(data: JsonObject[], item: Effective, indent: number, annotate: boolean): string[] {
    const keys = [...data[0].keys()];
    const annotations = annotate && this.options.comments
      ? keys.flatMap(key => {
          const s = this.resolver.property(item, key);
          const texts = [s.title, s.description].flatMap(text => text?.trim() ? [text.trim().replace(/\s+/g, " ")] : []);
          return texts.length ? [`${pad(indent)}# ${key}: ${texts.join(" - ")}`] : [];
        })
      : [];
    const rows = data.map(row => keys.map(key => this.token(row.get(key)!, this.resolver.property(item, key), true)));
    return [...annotations, ...this.rows([keys, ...rows], indent)];
  }

  private wrappedList(words: string[], indent: number, width: number): string[] {
    const lines: string[] = [];
    let line = "";
    let used = indent;
    for (const word of words) {
      const size = displayWidth(word);
      if (line && used + 1 + size > width) {
        lines.push(pad(indent) + line);
        line = "";
        used = indent;
      }
      if (line) {
        line += " ";
        used++;
      }
      line += word;
      used += size;
    }
    if (line) lines.push(pad(indent) + line);
    return lines;
  }

  private rows(rows: string[][], indent: number): string[] {
    const widths: number[] = [];
    const measured = rows.map(row => row.map((text, index) => {
      const width = displayWidth(text);
      widths[index] = Math.max(widths[index] ?? 0, width);
      return width;
    }));
    return rows.map((row, i) => pad(indent) + row.map((text, j) =>
      j === row.length - 1 ? text : text + pad(widths[j] - measured[i][j])).join("  "));
  }
}
