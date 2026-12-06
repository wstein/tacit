import { printBracketed } from "./bracketed.js";
import { TacitError } from "./errors.js";
import { bracketedContainer, controlCharacter, edgeWhitespace, invalidPhysicalControl, marker, openJsonToken, protectedWhitespace, schemaHeaderPrefix, tableHeader } from "./lexer.js";
import { FormatConfig, type FormatLayout } from "./format-config.js";
import { displayWidth } from "./display-width.js";
import { JsonNumber, jsonContainerAt, stringifyJson, type Json, type JsonObject } from "./json.js";
import { allows, container, emptyType, only, Resolver, schemaTypeName, type Effective } from "./schema.js";
import { assignmentPairs, bareAssignmentKey, bareMapKey, commaListWord, schemaRefWord, simpleListWord, validJson } from "./parser.js";
import { booleanValue, canWrapList, compact, literal, simpleListSchema } from "./typer.js";

export interface EncodeOptions {
  tables?: boolean;
  compact?: boolean;
  markers?: boolean;
  inlineLists?: boolean;
  inlineMaps?: boolean;
  listWidth?: number;
  comments?: boolean;
  schemaRef?: string;
  formatConfig?: FormatConfig;
  schemaFormat?: boolean;
  positional?: boolean;
}

export interface LayoutConstraints {
  hasSourceComments?: boolean;
  commentBoundaries?: WeakMap<JsonObject | Json[], Set<string>>;
  printWidth?: number;
}

type Form = { inline: string } | { block: string[] };
const pad = (indent: number) => " ".repeat(indent);
const scalar = (value: Json) => !(value instanceof Map || Array.isArray(value));
const renderedControl = new RegExp(invalidPhysicalControl.source, "gu");

export { displayWidth };

export function keyToken(key: string): string {
  return !key || protectedWhitespace.test(key) || controlCharacter.test(key) || key.startsWith('"') || key.startsWith("#") || bracketedContainer(key) ||
    key === "-" || key.includes("=") || (key.length > 1 && key.endsWith(":")) ? JSON.stringify(key) : key;
}

function schemaTypeWords(value: Json | undefined): string | undefined {
  if (Array.isArray(value) && value.length > 1 && value.every(schemaTypeName)) {
    return value.map(type => type === "null" ? JSON.stringify(type) : type).join(" ");
  }
}

function blockString(text: string): string[] | undefined {
  const lines = text.split("\n");
  if (lines.length < 2 || edgeWhitespace(text) || /^ *#/.test(lines.at(-1)!)) return;
  if (lines.some(line => /[ \t]$|^ *\t/.test(line) || invalidPhysicalControl.test(line))) return;
  return lines;
}

export class Encoder {
  private layouts?: WeakMap<JsonObject | Json[], FormatLayout>;
  private readonly compactProfile: boolean;
  private readonly inlineLists?: boolean;
  private readonly inlineMaps?: boolean;
  private readonly markers: boolean;
  private readonly tables: boolean;
  private readonly comments: boolean;
  private readonly formatConfig?: FormatConfig;

  private layout(value: JsonObject | Json[]): FormatLayout {
    const layout = this.layouts?.get(value);
    return layout === "positional" || layout === "named" ? "block" : layout ?? "auto";
  }

  private canBracket(value: Json, schema: Effective, keyed = false): boolean {
    if (!(value instanceof Map || Array.isArray(value))) return true;
    const layout = this.layout(value);
    if (layout !== "auto" && layout !== "inline") return false;
    if (value instanceof Map) {
      if (keyed && this.options.schemaFormat &&
          (schema.positionalOutput !== undefined || schema.positionalSeparator !== undefined) &&
          this.positionalEnabled(value, schema) && this.resolver.positional(schema)) return false;
      return [...value].every(([key, child]) => this.canBracket(child, this.resolver.property(schema, key), true));
    }
    const item = this.resolver.item(schema);
    return value.every(child => this.canBracket(child, item));
  }

  constructor(
    private readonly resolver: Resolver,
    private readonly options: EncodeOptions,
    private readonly constraints: LayoutConstraints = {},
  ) {
    this.formatConfig = options.schemaFormat ? FormatConfig.fromSchema(resolver.root, options.formatConfig) : options.formatConfig;
    this.compactProfile = options.compact ?? (this.formatConfig?.profile === "compact");
    this.inlineLists = options.inlineLists ?? this.formatConfig?.inlineLists;
    this.inlineMaps = options.inlineMaps ?? this.formatConfig?.inlineMaps;
    this.markers = options.markers ?? this.formatConfig?.markers ?? false;
    this.tables = options.tables ?? this.formatConfig?.tables ?? false;
    this.comments = options.comments ?? this.formatConfig?.comments ?? false;
    const width = options.listWidth;
    if (width !== undefined && (!Number.isSafeInteger(width) || width < 1)) {
      throw new TacitError("list width must be a positive integer");
    }
  }

  encode(data: Json): string {
    this.checkUnicode(data);
    if (this.options.schemaRef !== undefined) this.checkUnicode(this.options.schemaRef);
    this.layouts = this.formatConfig?.layoutsFor(data);
    const schema = this.resolver.resolve(this.resolver.root);
    if (this.options.schemaFormat) this.checkLocalFormat(data, schema, "");
    const form = this.value(data, schema, 0, true);
    let lines: string[];
    // A root string can otherwise look like a JSON document or a schema header.
    if (typeof data === "string" && (schemaHeaderPrefix(data) ||
        ((this.options.schemaRef === undefined || this.resolver.schemaKeyIsData()) && validJson(data)))) {
      lines = [stringifyJson(data)];
    } else if ("inline" in form) {
      const rawString = typeof data === "string" && !form.inline.startsWith('"');
      lines = [rawString && (container(schema) || form.inline.startsWith("#")) ? stringifyJson(data) : form.inline];
    } else {
      lines = form.block;
      if ((typeof data === "string" && lines[0]?.startsWith("#")) ||
          (lines.length === 1 && container(schema) &&
            (bracketedContainer(lines[0]) || validJson(lines[0]) || booleanValue(lines[0], schema) !== undefined))) {
        lines = [this.checkedBracketed(data, schema)];
      }
    }
    const header = [];
    const reference = this.options.schemaRef;
    if (reference !== undefined && !this.resolver.schemaKeyIsData()) {
      const key = this.formatConfig?.keyColon === "prefer" ? "$schema:" : "$schema";
      const token = !reference || protectedWhitespace.test(reference) || controlCharacter.test(reference) || (reference.startsWith('"') || reference.startsWith("#")) ? JSON.stringify(reference) : reference;
      header.push(`${key} ${token}`);
    }
    const preamble = [...header, ...this.notes(schema, 0, true)];
    let body = lines.join("\n");
    if (Array.isArray(data) || data instanceof Map) {
      // Unmarked items or rows can together look like a different JSON value,
      // including when a Tacit header or generated notes precede the container.
      const json = jsonContainerAt(body, body.search(/[^ \t\r\n]/));
      if (json && /^[ \t\r\n]*$/.test(body.slice(json.end)) &&
          stringifyJson(json.value) !== stringifyJson(data)) {
        body = this.checkedBracketed(data, schema);
      }
    }
    const firstItem = Array.isArray(data) ? data[0] : undefined;
    if (typeof firstItem === "string" && bracketedContainer(firstItem) &&
        (body === firstItem || body.startsWith(firstItem + "\n"))) {
      body = stringifyJson(firstItem) + body.slice(firstItem.length);
    }
    const rendered = ([...preamble, body].join("\n") + "\n").replace(renderedControl,
      char => "\\u" + char.charCodeAt(0).toString(16).padStart(4, "0"));
    this.checkUnicode(rendered);
    return rendered;
  }

  private checkUnicode(value: Json): void {
    if (typeof value === "string" && !value.isWellFormed()) {
      throw new TacitError("unpaired Unicode surrogate");
    }
    if (Array.isArray(value)) {
      for (const child of value) this.checkUnicode(child);
    } else if (value instanceof Map) {
      for (const [key, child] of value) {
        this.checkUnicode(key);
        this.checkUnicode(child);
      }
    }
  }

  private checkLocalFormat(value: Json, schema: Effective, path: string): void {
    if (schema.localFormatError !== undefined) {
      throw new TacitError(`${schema.localFormatError} at data JSON Pointer ${JSON.stringify(path)}`);
    }
    if (value instanceof Map) {
      for (const [key, child] of value) {
        const segment = key.replace(/~/g, "~0").replace(/\//g, "~1");
        this.checkLocalFormat(child, this.resolver.property(schema, key), path + "/" + segment);
      }
    } else if (Array.isArray(value) && value.length > 0) {
      const item = this.resolver.item(schema);
      value.forEach((child, index) => this.checkLocalFormat(child, item, path + "/" + index));
    }
  }

  private bracketed(value: Json): string {
    const format = this.formatConfig;
    return printBracketed(value, format?.listSeparator === "comma");
  }

  private checkedBracketed(value: Json, schema: Effective): string {
    const mismatch = this.resolver.typeMismatch(value, schema);
    if (mismatch) {
      throw new TacitError(`value ${stringifyJson(mismatch.value)} at ${mismatch.path} does not match schema type`);
    }
    return this.bracketed(value);
  }

  private value(v: Json, s: Effective, indent: number, annotate: boolean, pack = false, prefixWidth = indent): Form {
    this.resolver.positional(s);
    if (v instanceof Map || Array.isArray(v)) {
      const kind = v instanceof Map ? "object" : "array";
      if (!allows(s, kind)) throw new TacitError(`${kind} does not match schema type`);
      if (!(v instanceof Map ? v.size : v.length)) {
        const explicit = this.formatConfig
          ? this.formatConfig.emptyCollections === "explicit" : this.compactProfile;
        return !explicit && emptyType(s) === kind ? { block: [] } : { inline: stringifyJson(v) };
      }
      if (this.formatConfig?.inlineContainers === "bracketed" &&
          !this.comments && !this.constraints.hasSourceComments) {
        const inline = this.bracketed(v);
        const width = Math.min(this.constraints.printWidth ?? Infinity, this.formatConfig.lineWidth ?? 100);
        if ([...inline].length + prefixWidth <= width && this.canBracket(v, s) && !this.resolver.typeMismatch(v, s)) return { inline };
      }
      return { block: v instanceof Map ? this.object(v, s, indent, annotate, pack) : this.array(v, s, indent, annotate) };
    }
    const lines = typeof v === "string" && allows(s, "string") && !container(s) ? blockString(v) : undefined;
    if (lines) return { block: lines.map(line => line ? pad(indent) + line : "") };
    return { inline: this.token(v, s) };
  }

  private enumWords(value: Json): string | undefined {
    if (!Array.isArray(value) || !value.length || !value.every(scalar) ||
        this.layout(value) === "block" || this.constraints.commentBoundaries?.has(value)) return;
    return value.map(item => typeof item === "string" && !simpleListWord(item)
      ? stringifyJson(item) : this.token(item, {})).join(" ");
  }

  token(value: Json, s: Effective, cell = false, _first = cell): string {
    if (typeof value === "string") {
      const quote = !allows(s, "string") || !value || edgeWhitespace(value) || value.startsWith('"') || value.startsWith("=") ||
        marker(value) || controlCharacter.test(value) ||
        (cell && (value.includes(this.compactProfile ? " " : "  ") || /(?:^|[ =])[\[{(]/.test(value))) ||
        (value.startsWith("#") || value.includes(" #")) || literal(value, s) || (bracketedContainer(value) && container(s)) ||
        (allows(s, "object") && assignmentPairs(value, 2));
      return quote ? JSON.stringify(value) : value;
    }
    const kind = value === null ? "null" : value instanceof JsonNumber
      ? value.integral ? "integer" : "number"
      : "boolean";
    if (!scalar(value) || !allows(s, kind)) throw new TacitError(`value ${stringifyJson(value)} does not match schema type`);
    if (typeof value === "boolean" && !allows(s, "string")) {
      if (this.formatConfig?.booleanStyle === "yes-no") return value ? "yes" : "no";
      if (this.formatConfig?.booleanStyle === "on-off") return value ? "on" : "off";
    }
    return stringifyJson(value);
  }

  private notes(s: Effective, indent: number, annotate: boolean): string[] {
    if (!annotate || !this.comments) return [];
    return [s.title, s.description].flatMap(text => text?.trim()
      ? text.trim().split(/\r\n?|\n/).map(line => pad(indent) + (line.trimEnd() ? "# " + line.trimEnd() : "#"))
      : []);
  }

  private object(data: JsonObject, schema: Effective, indent: number, annotate: boolean, pack = false, skip = 0): string[] {
    const output: string[] = [];
    let pending: { assignment: string; ordinary: string }[] = [];
    const flush = () => {
      if (pending.length === 1) output.push(pending[0].ordinary);
      if (pending.length > 1) output.push(pad(indent) + pending.map(pair => pair.assignment).join(" "));
      pending = [];
    };
    for (const [index, [key, child]] of [...data].slice(skip).entries()) {
      const property = this.resolver.property(schema, key);
      let token = keyToken(key);
      if ((indent === 0 && key === "$schema" && !this.resolver.schemaKeyIsData()) ||
          (index === 0 && literal(token, schema))) token = JSON.stringify(key);
      const keyColon = this.formatConfig?.keyColon;
      // "maps": a colon on keys the schema does not declare under "properties"
      const colon = key === "$schema" ? "" : keyColon === "prefer" ? ":"
        : keyColon === "maps" && !schema.properties?.has(key) ? ":" : "";
      const head = pad(indent) + token + colon;
      if (this.compactProfile && (child instanceof Map || Array.isArray(child)) && this.layout(child) !== "block") {
        if (property.schemaSyntax === "subschema" && child instanceof Map && child.keys().next().value === "type" &&
            !this.constraints.commentBoundaries?.get(child)?.has("type")) {
          const type = child.get("type")!;
          const words = Array.isArray(type) && (this.layout(type) === "block" || this.constraints.commentBoundaries?.has(type))
            ? undefined : schemaTypeWords(type);
          const suffix = schemaTypeName(type) ? type : words;
          if (suffix && this.fits(head + " " + suffix)) {
            const prefix = head + " " + suffix;
            const named = this.formatConfig?.schemaKeywordPacking === "inline"
              ? this.schemaAssignments(child, property, annotate) : undefined;
            flush();
            output.push(...this.notes(property, indent, annotate));
            if (named && this.fits(prefix + " " + named)) output.push(prefix + " " + named);
            else output.push(prefix, ...this.object(child, property, indent + 2, annotate, false, 1));
            continue;
          }
        }
        if (property.schemaSyntax === "subschema" && child instanceof Map && child.keys().next().value === "enum" &&
            !this.constraints.commentBoundaries?.get(child)?.has("enum")) {
          const values = child.get("enum")!;
          const words = this.enumWords(values);
          const line = head + " enum " + words;
          if (words && this.fits(line)) {
            flush();
            output.push(...this.notes(property, indent, annotate), line,
              ...this.object(child, property, indent + 2, annotate, false, 1));
            continue;
          }
        }
        if (property.schemaSyntax === "enum") {
          const words = this.enumWords(child);
          if (words && this.fits(head + " " + words)) {
            flush();
            output.push(...this.notes(property, indent, annotate), head + " " + words);
            continue;
          }
        }
        if (property.schemaSyntax === "type" && Array.isArray(child) && !this.constraints.commentBoundaries?.has(child)) {
          const words = schemaTypeWords(child);
          if (words && this.fits(head + " " + words)) {
            flush();
            output.push(...this.notes(property, indent, annotate), head + " " + words);
            continue;
          }
        }
      }
      const positional = child instanceof Map ? this.positionalLines(child, property, head, indent, annotate) : undefined;
      if (positional) {
        flush();
        output.push(...this.notes(property, indent, annotate), ...positional);
        continue;
      }
      const compactValue = this.simpleList(child, property, head) ?? this.simpleMap(child, property, annotate, head);
      const form = compactValue === undefined
        ? this.value(child, property, indent + 2, annotate, false, [...head].length + 1)
        : { inline: compactValue };
      const lines = "inline" in form
        ? [head + " " + (typeof child === "string" && form.inline === child && openJsonToken(child)
          ? stringifyJson(child) : form.inline)]
        : child instanceof Map && this.layout(child) !== "block" ? this.objectMemberLines(head, form.block, indent) : [head, ...form.block];
      const notes = this.notes(property, indent, annotate);
      const canPack = this.layout(data) !== "block" && (this.formatConfig?.packing !== "records" || pack) &&
        (this.compactProfile || (pack && this.inlineMaps)) && "inline" in form &&
        !notes.length && bareAssignmentKey(key) && !(indent === 0 && key === "$schema");
      const assignment = canPack ? this.mapToken(child, property)
        : undefined;
      if (assignment !== undefined && !this.constraints.commentBoundaries?.get(data)?.has(key)) {
        const pair = key + "=" + assignment;
        if (pending.length && (this.constraints.printWidth !== undefined || this.formatConfig?.lineWidth !== undefined) &&
            !this.fits(pad(indent) + [...pending.map(item => item.assignment), pair].join(" "))) flush();
        pending.push({ assignment: pair, ordinary: lines[0] });
      } else {
        flush();
        output.push(...notes, ...lines);
      }
    }
    flush();
    return output;
  }

  private schemaAssignments(data: JsonObject, schema: Effective, annotate: boolean): string | undefined {
    if (this.constraints.commentBoundaries?.has(data)) return;
    const assignments: string[] = [];
    for (const [key, value] of [...data].slice(1)) {
      const property = this.resolver.property(schema, key);
      if (!bareAssignmentKey(key) || this.notes(property, 0, annotate).length) return;
      const token = this.mapToken(value, property);
      if (token === undefined) return;
      assignments.push(key + "=" + token);
    }
    return assignments.join(" ");
  }

  private positionalEnabled(data: JsonObject, schema: Effective): boolean {
    const layout = this.layouts?.get(data);
    if (layout === "named" || layout === "block") return false;
    const local = this.options.schemaFormat ? schema.positionalOutput : undefined;
    return this.options.positional ?? (layout === "positional" || (local ?? this.formatConfig?.positional ?? false));
  }

  private positionalLines(
    data: JsonObject, schema: Effective, head: string, indent: number, annotate: boolean,
  ): string[] | undefined {
    if (!this.positionalEnabled(data, schema) || this.constraints.commentBoundaries?.has(data)) return;
    const fields = this.resolver.positional(schema);
    if (!fields) return;
    const keys = [...data.keys()];
    if (!fields.every((key, index) => keys[index] === key)) return;
    const values: Json[] = [];
    const tokens: string[] = [];
    const commaTokens: string[] = [];
    for (const [index, key] of fields.entries()) {
      const property = this.resolver.property(schema, key);
      const value = data.get(key)!;
      if (this.notes(property, 0, annotate).length || !scalar(value)) return;
      const token = this.token(value, property);
      const quoteSpace = !simpleListWord(token) || token.includes("=") || token.endsWith(",") || openJsonToken(token) ||
        (index === 0 && schema.properties?.has(bareMapKey(token)));
      const quoteComma = !commaListWord(token) || token.includes("=") || openJsonToken(token) ||
        (index === 0 && schema.properties?.has(bareMapKey((token + ",").split(" ", 1)[0])));
      values.push(value);
      tokens.push(typeof value === "string" && quoteSpace ? stringifyJson(value) : token);
      commaTokens.push(typeof value === "string" && quoteComma ? stringifyJson(value) : token);
    }
    const localSeparator = this.options.schemaFormat ? schema.positionalSeparator : undefined;
    const separator = localSeparator ?? this.formatConfig?.positionalSeparator ?? "space";
    const autoComma = separator === "auto" &&
      values.some((value, index) => typeof value === "string" && value.includes(" ") &&
        commaTokens[index] === value && tokens[index] !== value) &&
      !values.some(value => typeof value === "string" && value.includes(", "));
    const commaPrefix = commaTokens.join(", ");
    const commaHeader = head + " " + commaPrefix;
    const useComma = fields.length > 1 && (separator === "comma" || autoComma) &&
      !schema.properties?.has(bareMapKey(commaPrefix.split(" ", 1)[0])) && this.fits(commaHeader);
    const prefix = useComma ? commaPrefix : tokens.join(" ");
    const header = head + " " + prefix;
    if (schema.properties?.has(bareMapKey(prefix.split(" ", 1)[0])) ||
        (prefix.startsWith('"') && validJson(prefix)) || !this.fits(header)) return;
    return [header, ...this.object(data, schema, indent + 2, annotate, false, fields.length)];
  }

  private objectMemberLines(head: string, block: string[], indent: number): string[] {
    if (this.compactProfile && this.inlineMaps !== false && block.length > 1) {
      const first = block[0].slice(indent + 2);
      if (assignmentPairs(first, 2) && this.fits(head + " " + first)) return [head + " " + first, ...block.slice(1)];
    }
    return [head, ...block];
  }

  private fits(line: string): boolean {
    const width = this.constraints.printWidth;
    const codePoints = this.formatConfig?.lineWidth;
    return (width === undefined || displayWidth(line) <= width) &&
      (codePoints === undefined || [...line].length <= codePoints);
  }

  private simpleList(value: Json, schema: Effective, head: string): string | undefined {
    if (!Array.isArray(value) || !simpleListSchema(schema) || !value.length || !value.every(scalar)) return;
    const layout = this.layout(value);
    if (layout === "block" || !(layout === "inline" || (this.inlineLists ?? this.compactProfile))) return;
    const item = this.resolver.item(schema);
    if (container(item) || this.constraints.commentBoundaries?.has(value)) return;
    const tokens = value.map(child => this.token(child, item));
    const separator = this.formatConfig?.listSeparator ?? "auto";
    const savesQuotes = value.some((child, index) => typeof child === "string" &&
      child.includes(" ") && tokens[index] === child && commaListWord(child) && !openJsonToken(child));
    const useComma = tokens.length > 1 && (separator === "comma" || (separator === "auto" &&
      savesQuotes && !value.some(child => typeof child === "string" && child.includes(", "))));
    const fits = (text: string) =>
      (this.options.listWidth === undefined || displayWidth(head + " " + text) <= this.options.listWidth) &&
      (this.formatConfig?.lineWidth === undefined || this.fits(head + " " + text));
    if (useComma) {
      const comma = tokens.map((token, index) => {
        const child = value[index];
        return typeof child === "string" && (!commaListWord(token) || openJsonToken(token)) ? stringifyJson(child) : token;
      }).join(", ");
      if (fits(comma)) return comma;
    }
    const words = tokens.map((token, index) => {
      const child = value[index];
      return typeof child === "string" && (!simpleListWord(token) || token.startsWith(",") || token.endsWith(",") || openJsonToken(token))
        ? stringifyJson(child) : token;
    });
    const text = words.join(" ");
    if (!fits(text)) return;
    if ((words.length > 1 || !text.startsWith('"')) && !literal(text, schema)) return text;
  }

  private simpleMap(value: Json, schema: Effective, annotate: boolean, head: string): string | undefined {
    if (!(value instanceof Map) || !allows(schema, "object") || !value.size) return;
    const layout = this.layout(value);
    if (layout === "block" || !(layout === "inline" || (this.inlineMaps ?? this.compactProfile))) return;
    if (this.constraints.commentBoundaries?.has(value)) return;
    if (this.formatConfig?.packing === "records" && layout !== "inline" && !this.inlineMaps) return;
    const separator = this.formatConfig?.assignmentSeparator;
    const positionalOverlap = this.resolver.positional(schema) && !schema.properties?.has(value.keys().next().value!);
    const explicit = separator === "equals" || (separator === undefined && this.compactProfile) ||
      positionalOverlap || !compact(schema) || [...value.keys()].some(key =>
        !bareAssignmentKey(key) || (schema.schemaSyntax === "subschema" && !schema.properties?.has(key)));
    if (!compact(schema) && value.size < 2) return;
    const words: string[] = [];
    for (const [key, child] of value) {
      const property = this.resolver.property(schema, key);
      if (this.notes(property, 0, annotate).length) return;
      let token = this.mapToken(child, property);
      if (token === undefined) return;
      if (!explicit && typeof child === "string" && token.includes("=") && !token.startsWith('"')) token = stringifyJson(child);
      const name = bareAssignmentKey(key) ? key : stringifyJson(key);
      words.push(explicit ? name + "=" + token : name + " " + token);
    }
    const text = words.join(" ");
    if (this.fits(head + " " + text)) return text;
  }

  private mapToken(value: Json, schema: Effective): string | undefined {
    if (!scalar(value)) return;
    const token = this.token(value, schema);
    return typeof value === "string" && (!simpleListWord(token) || openJsonToken(token)) ? stringifyJson(value) : token;
  }

  private array(data: Json[], schema: Effective, indent: number, annotate: boolean): string[] {
    const item = this.resolver.item(schema);
    const layout = this.layout(data);
    if (!allows(schema, "object")) {
      if (only(item, "object") && data.every((value): value is JsonObject => value instanceof Map && value.size > 0)) {
        const useTable = (["table", "nested-table"].includes(layout) ||
          (!["groups", "markers", "block"].includes(layout) && this.tables)) &&
          !data.some(row => {
            const rowLayout = this.layouts?.get(row);
            return rowLayout === "named" || rowLayout === "positional";
          });
        if (useTable && layout !== "nested-table" && this.tableable(data, item, indent) &&
            !data.some(row => this.constraints.commentBoundaries?.has(row))) {
          const table = this.table(data, item, indent, annotate);
          if (table.every(line => this.fits(line))) return table;
        } else if (useTable && !(layout === "auto" && this.markers)) {
          const table = this.nestedTable(data, item, indent, annotate);
          if (table?.every(line => this.fits(line))) return table;
        }
        if (layout === "markers" || (!["groups", "table", "nested-table", "block"].includes(layout) && this.markers)) {
          return this.markedItems(data, item, indent, annotate);
        }
        const groups = data.map((value, index) => {
          const lines = this.object(value, item, indent, annotate && index === 0, true);
          if (lines.length < 2 || !assignmentPairs(lines[0].slice(indent), 1)) return lines;
          const continuation = lines.slice(1).map(line => line ? "  " + line : line);
          return continuation.every(line => this.fits(line)) ? [lines[0], ...continuation] : lines;
        });
        const first = groups[0].find(line => !line.trimStart().startsWith("#"))!;
        if (!tableHeader(first.slice(indent))) return groups.flatMap((lines, index) => index ? ["", ...lines] : lines);
      } else if (only(item, "array")) {
        const cell = this.resolver.item(item);
        if (!container(cell) && data.every((value): value is Json[] => Array.isArray(value) && value.length > 0 && value.every(scalar))) {
          const cells = data.map(row => row.map(value => this.token(value, cell, true)));
          if (indent === 0 && schemaHeaderPrefix(cells[0].join("  "))) {
            cells[0][0] = stringifyJson(data[0][0]);
          }
          const rows = this.rows(cells, indent);
          if (this.formatConfig?.lineWidth === undefined || rows.every(line => this.fits(line))) return rows;
        }
      } else if (!only(item, "object") && data.every(scalar)) {
        const words = data.map(value => this.token(value, item, false, true));
        if (indent === 0 && schemaHeaderPrefix(words[0])) words[0] = stringifyJson(data[0]);
        if (this.options.listWidth !== undefined && canWrapList(item) && words.every(simpleListWord)) {
          return this.wrappedList(words, indent, this.options.listWidth, this.constraints.commentBoundaries?.get(data));
        }
        return words.map(word => pad(indent) + word);
      }
    }

    return this.markedItems(data, item, indent, annotate);
  }

  private markedItems(data: Json[], item: Effective, indent: number, annotate: boolean): string[] {
    return data.flatMap((value, index) => {
      if (value instanceof Map && value.size === 0) return [pad(indent) + "- {}"];
      if (this.compactProfile && item.schemaSyntax === "subschema" && value instanceof Map && value.size === 1 &&
          this.layout(value) !== "block" && !this.constraints.commentBoundaries?.has(value) &&
          !this.notes(this.resolver.property(item, "$ref"), indent + 2, annotate && index === 0).length) {
        const ref = value.get("$ref");
        if (typeof ref === "string" && !ref.startsWith("#") && simpleListWord(ref) && schemaRefWord(ref) && !ref.endsWith(":") && !assignmentPairs(ref, 1)) {
          const line = pad(indent) + "- " + ref;
          if (this.fits(line)) return [line];
        }
      }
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

  private columnNotes(keys: string[], item: Effective, indent: number, annotate: boolean): string[] {
    return annotate && this.comments
      ? keys.flatMap(key => {
          const s = this.resolver.property(item, key);
          const texts = [s.title, s.description].flatMap(text => text?.trim() ? [text.trim().replace(/\s+/g, " ")] : []);
          return texts.length ? [`${pad(indent)}# ${key}: ${texts.join(" - ")}`] : [];
        })
      : [];
  }

  private table(data: JsonObject[], item: Effective, indent: number, annotate: boolean): string[] {
    const keys = [...data[0].keys()];
    const rows = data.map(row => keys.map(key => this.token(row.get(key)!, this.resolver.property(item, key), true)));
    return [...this.columnNotes(keys, item, indent, annotate), ...this.rows([keys, ...rows], indent)];
  }

  private nestedTable(data: JsonObject[], item: Effective, indent: number, annotate: boolean): string[] | undefined {
    const prefixes = data.map(row => {
      const keys: string[] = [];
      for (const [key, value] of row) {
        if (!scalar(value) || keyToken(key) !== key ||
            (indent === 0 && key === "$schema" && !this.resolver.schemaKeyIsData()) ||
            (keys.length && this.constraints.commentBoundaries?.get(row)?.has(key))) break;
        keys.push(key);
      }
      return keys;
    });
    const keys = prefixes.reduce((longest, prefix) => prefix.length > longest.length ? prefix : longest, []);
    if (keys.length < 2 || !tableHeader(keys.join("  ")) ||
        !prefixes.every(prefix => prefix.length && prefix.every((key, index) => key === keys[index])) ||
        !data.some((row, index) => row.size > prefixes[index].length)) return;

    const tokens = prefixes.map((prefix, index) => prefix.map(key => {
      const value = data[index].get(key)!;
      return typeof value === "string" && !simpleListWord(value) ? stringifyJson(value)
        : this.token(value, this.resolver.property(item, key), true);
    }));
    const [header, ...rows] = this.rows([keys, ...tokens], indent);
    return [...this.columnNotes(keys, item, indent, annotate), header,
      ...data.flatMap((row, index) => [
        ...(index ? [""] : []), rows[index],
        ...this.object(row, item, indent + 2, annotate && index === 0, false, prefixes[index].length),
      ])];
  }

  private wrappedList(words: string[], indent: number, width: number, boundaries?: Set<string>): string[] {
    const lines: string[] = [];
    let line = "";
    let used = indent;
    for (const [index, word] of words.entries()) {
      const size = displayWidth(word);
      if (line && (used + 1 + size > width || boundaries?.has(String(index)))) {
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
