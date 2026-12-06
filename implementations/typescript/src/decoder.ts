import { Arguments, bracketedEnd, parseBracketed, type BracketedValue } from "./bracketed.js";
import { jsonContainerAt, stringifyJson, type Json, type JsonObject, quotedLength } from "./json.js";
import { allows, container, only, Resolver, schemaTypeName, type Effective } from "./schema.js";
import {
  assignmentPairs, bareMapKey, booleanValue, positionalSplit, canWrapList, compact, empty, headerLine, inline as inlineScalar, bracketedContainer, literal, mapValueToken, marker, readHeader,
  lineCommentOffset, scan, schemaRefWord, simpleListSchema, inlineListTokens, simpleListTokens, simpleListWord, simpleMapKey, splitKey, tableHeader, TacitError, validJson, type Line,
} from "./syntax.js";

export interface SourceRange { from: number; to: number }

export interface DocumentLayout {
  comments: Map<number, Line>;
  anchors: Map<string, Line>;
  tableColumns: Map<string, Map<string, SourceRange>>;
  multilineValues: Set<number>;
}

export class Decoder {
  private readonly lines: Line[];
  private path = "";
  private readonly rawControl?: { raw: string; line: number; offset: number };
  private readonly textBlockLines = new Set<number>();
  private examinedThrough = 0;
  readonly layout?: DocumentLayout;

  constructor(
    private readonly source: string,
    private readonly resolver: Resolver,
    trackLayout = false,
    private readonly observeBracketed?: (text: string, line: number) => void,
  ) {
    const physical = source.split("\n");
    if (!source.isWellFormed()) {
      const line = physical.findIndex(raw => !raw.isWellFormed()) + 1;
      throw new TacitError("unpaired Unicode surrogate", line);
    }
    for (const [index, raw] of physical.entries()) {
      const end = index < physical.length - 1 && raw.endsWith("\r") ? -1 : raw.length;
      const offset = raw.slice(0, end).search(/[\x00-\x08\x0b-\x1f\x7f]/);
      if (offset >= 0) {
        this.rawControl = { raw, line: index + 1, offset };
        break;
      }
    }
    this.lines = scan(source, true);
    if (trackLayout) {
      const commentOwners = new Map<number, number>();
      for (const line of this.lines) {
        const physicalCount = line.raw.split("\n").length;
        for (let offset = 1; offset < physicalCount; offset++) {
          commentOwners.set(line.number + offset, line.number);
        }
      }
      this.layout = {
        comments: new Map(scan(source).flatMap(line => {
          const commentOwner = commentOwners.get(line.number);
          if (line.comment) return [[line.number, { ...line, commentOwner }]];
          if (line.inlineComment === undefined) return [];
          return [[line.number, {
            ...line, start: line.start + line.inlineComment,
            raw: line.raw.slice(line.inlineComment), indent: 0, commentOwner,
          }]];
        })),
        anchors: new Map(),
        tableColumns: new Map(),
        multilineValues: new Set(),
      };
    }
  }

  private at<T>(key: string | number, line: Line, read: () => T): T {
    if (!this.layout) return read();
    const parent = this.path;
    this.path += "/" + String(key).replace(/~/g, "~0").replace(/\//g, "~1");
    this.layout.anchors.set(this.path, line);
    try { return read(); }
    finally { this.path = parent; }
  }

  decode(): Json {
    let lastLine = Infinity;
    try {
      return this.document();
    } catch (error) {
      // Later, unread lines have not been classified as text block content.
      const line = error instanceof TacitError ? error.line : undefined;
      const logicalLine = this.lines.find(candidate => candidate.number === line);
      lastLine = line === undefined ? 0 : Math.max(this.examinedThrough,
        line + (logicalLine?.raw.split("\n").length ?? 1) - 1);
      throw error;
    } finally {
      for (const [index, raw] of this.source.split("\n").entries()) {
        if (index >= lastLine || index + 1 > (this.rawControl?.line ?? Infinity)) break;
        const tab = raw.indexOf("\t");
        if (index + 1 === this.rawControl?.line && tab > this.rawControl.offset) break;
        if (tab < 0 || this.textBlockLines.has(index + 1) || tab >= (lineCommentOffset(raw) ?? Infinity)) continue;
        const column = [...raw.slice(0, tab)].length + 1;
        throw new TacitError("Tab is not allowed here. Use a space. Column " + column + ".", index + 1, "syntax", column);
      }
      if (this.rawControl) {
        const { raw, line, offset } = this.rawControl;
        const column = [...raw.slice(0, offset)].length + 1;
        const hex = raw.charCodeAt(offset).toString(16).padStart(4, "0").toUpperCase();
        const literal = this.textBlockLines.has(line) || offset >= (lineCommentOffset(raw) ?? Infinity);
        const hint = literal ? "" : `; use an escape such as "\\u${hex}" in a quoted string`;
        throw new TacitError(`control character U+${hex} is not allowed${hint}`, line, "syntax", column);
      }
    }
  }

  private document(): Json {
    const head = headerLine(this.lines);
    if (head) {
      this.resolver.assertProfileSelection(readHeader(head));
      this.layout?.anchors.set("$header", head);
      if (!this.resolver.schemaKeyIsData()) {
        this.lines[this.lines.indexOf(head)] = { ...head, text: "", raw: "", comment: true };
      }
    }
    const s = this.resolver.resolve(this.resolver.root);
    this.resolver.positional(s);
    const first = this.lines.findIndex(line => line.text);
    if (first < 0) return empty(s, 1);
    const end = this.lines.findLastIndex(line => line.text) + 1;
    const line = this.lines[first];
    this.layout?.anchors.set("", line);
    if (end > first + 1 && container(s) && bracketedContainer(line.text)) {
      const last = this.lines[end - 1];
      const body = this.source.slice(line.start + line.indent, last.end);
      const json = jsonContainerAt(body);
      if (json && /^[ \t\r\n]*$/.test(body.slice(json.end))) {
        // The rejected JSON candidate spans every content line in this range.
        this.examinedThrough = last.number + last.raw.split("\n").length - 1;
        throw new TacitError("JSON input is not supported; convert with `tacit encode SCHEMA data.json`", line.number);
      }
    }
    if (end > first + 1 && container(s) && bracketedContainer(line.text) && !bracketedEnd(line.text)) {
      throw new TacitError("invalid or unclosed multiline container", line.number);
    }
    if (!container(s) && line.raw.includes("\n")) return this.block(first, end, s, line);
    if (end === first + 1 && only(s, "array") && only(this.resolver.item(s), "array")) {
      const firstCell = bracketedEnd(line.text) ?? jsonContainerAt(line.text)?.end;
      if (firstCell !== undefined && line.text.startsWith("  ", firstCell)) {
        return this.block(first, end, s, line);
      }
    }
    if (end === first + 1 &&
        ((!container(s) && !line.text.includes("\n")) || bracketedContainer(line.text) ||
          validJson(line.text) || booleanValue(line.text, s) !== undefined)) {
      return this.inline(line.text, s, line.number, true);
    }
    return this.block(first, end, s, line);
  }

  private inline(text: string, schema: Effective, line: number, root = false): Json {
    if (bracketedContainer(text) && container(schema)) {
      const normalized = text.replaceAll("\n", " ");
      let value: BracketedValue;
      try { value = parseBracketed(normalized, text); }
      catch (error) { throw new TacitError((error as Error).message, line); }
      if (text !== normalized) this.layout?.multilineValues.add(line);
      this.observeBracketed?.(normalized, line);
      return this.checkContainer(this.typeBracketed(value, schema, line, "", root), schema, line, root);
    }
    return inlineScalar(text, schema, line);
  }

  private typeBracketed(value: BracketedValue, schema: Effective, line: number, path: string, root: boolean): Json {
    if (value instanceof Arguments) {
      const fields = this.resolver.positional(schema);
      const entries = new Map<string, BracketedValue>();
      let position = 0;
      for (const arg of value.entries) {
        const key = arg.key ?? fields?.[position++];
        if (key === undefined) throw new TacitError(fields ? "too many positional arguments" : "positional arguments require x-tacit-positional", line);
        if (entries.has(key)) throw new TacitError(`duplicate argument ${JSON.stringify(key)}`, line);
        entries.set(key, arg.value);
      }
      return this.typeBracketed(entries, schema, line, path, root);
    }
    if (value instanceof Map) {
      return new Map([...value].map(([key, child]) => [
        key,
        this.typeBracketed(child, this.resolver.property(schema, key), line,
          path + "/" + key.replace(/~/g, "~0").replace(/\//g, "~1"), root),
      ]));
    }
    if (Array.isArray(value)) {
      const item = this.resolver.item(schema);
      return value.map((child, index) => this.typeBracketed(child, item, line, path + "/" + index, root));
    }
    try {
      return inlineScalar(value.text, schema, line);
    } catch (error) {
      if (!(error instanceof TacitError) || error.kind !== "type" || value.text.startsWith('"')) throw error;
      const location = path ? " at " + path : "";
      const context = path && !root ? " (JSON pointer relative to this container)" : "";
      const hint = value.text.includes(",") && allows(schema, "integer") ? "; use `, ` between entries" : "";
      throw new TacitError(JSON.stringify(value.text) + location + " is not a valid " +
        [...schema.types ?? []].join("|") + context + hint, line, "type");
    }
  }

  private checkContainer(value: Json, schema: Effective, line: number, root: boolean): Json {
    const mismatch = this.resolver.typeMismatch(value, schema);
    if (mismatch) {
      const location = mismatch.path ? ` at ${mismatch.path}` : "";
      const context = mismatch.path && !root ? " (JSON pointer relative to this container)" : "";
      throw new TacitError(`${stringifyJson(mismatch.value)}${location} is not a valid ${[...mismatch.schema.types!].join("|")}${context}`, line, "type");
    }
    return value;
  }

  private blockEnd(start: number, end: number, indent: number): number {
    let last = start;
    for (let index = start; index < end; index++) {
      const line = this.lines[index];
      if (!line.text) continue;
      if (line.indent <= indent) break;
      last = index + 1;
    }
    return last;
  }

  private schemaTypeList(token: string, line: Line): string[] | undefined {
    if (!token.includes(" ") || bracketedContainer(token) || validJson(token)) return;
    const words = simpleListTokens(token, line.number);
    if (!words || words.length < 2) return;
    const values = words.map(word => inlineScalar(word, { types: new Set(["string"]) }, line.number));
    if (values.every(schemaTypeName)) return values;
  }

  private subschemaHead(token: string, schema: Effective, line: Line): JsonObject | undefined {
    const split = positionalSplit(token, line.number);
    if (!split) return;
    const [words, assignments] = split;
    const text = words.join(" ");
    const type = schemaTypeName(text) ? text : this.schemaTypeList(text, line);
    const ref = words.length === 1 && schemaRefWord(words[0]) ? words[0] : undefined;
    const key = type === undefined ? "$ref" : "type";
    const value = type ?? ref;
    if (value !== undefined) {
      const result: JsonObject = new Map([[key, this.at(key, line, () => value)]]);
      this.assign(result, assignments, schema, line);
      return result;
    }
    if (assignments.length && words.length === 1 && !words[0].startsWith('"')) {
      throw new TacitError(`${JSON.stringify(words[0])} is not a JSON Schema type`, line.number);
    }
  }

  private member(token: string | undefined, start: number, end: number, s: Effective, line: Line, keyed = false): Json {
    const fields = keyed ? this.resolver.positional(s) : undefined;
    if (token !== undefined) {
      if (token.includes("\n") && !container(s)) throw new TacitError("value and indented block", line.number);
      if (keyed && s.schemaSyntax === "enum" && !bracketedContainer(token)) {
        const words = simpleListTokens(token, line.number);
        if (!words?.length) throw new TacitError("expected scalar enum values", line.number);
        if (start < end) throw new TacitError("value and indented block", line.number);
        return words.map(word => inlineScalar(word, {}, line.number));
      }
      if (keyed && s.schemaSyntax === "type") {
        const types = this.schemaTypeList(token, line);
        if (types) {
          if (start < end) throw new TacitError("value and indented block", line.number);
          return types;
        }
      }

      if (keyed && allows(s, "object")) {
        const prefix = token.split(" ", 1)[0];
        let pairs = compact(s) ? assignmentPairs(token, 1, line.number, true) : assignmentPairs(token, 2);
        let map: JsonObject | undefined;
        if (!pairs && s.schemaSyntax === "subschema") {
          if (token.startsWith("enum ")) {
            const values = this.at("enum", line, () => this.member(token.slice(5).replace(/^ +/, ""), end, end,
              this.resolver.property(s, "enum"), line, true));
            if (!Array.isArray(values)) throw new TacitError("expected enum array", line.number);
            map = new Map([["enum", values]]);
          } else {
            map = this.subschemaHead(prefix === "type" ? token.slice(5).replace(/^ +/, "") : token, s, line);
          }
        }
        if (!map && !pairs && !bracketedContainer(token) && !(token.startsWith('"') && validJson(token))) {
          if (fields && !s.properties?.has(bareMapKey(prefix))) {
            const split = positionalSplit(token, line.number, true);
            if (split?.[2] && split[0].length > fields.length) {
              throw new TacitError(`expected 1 to ${fields.length} positional values, found ${split[0].length}; quote a value containing comma-space`, line.number);
            }
            if (!split || !split[0].length || split[0].length > fields.length) {
              throw new TacitError(`expected 1 to ${fields.length} positional values before named values`, line.number);
            }
            const [words, named] = split;
            pairs = [...words.map((word, index): [string, string] => [fields[index], word]), ...named];
          } else if (compact(s) && token.includes(" ") && !token.startsWith('"')) {
            map = this.simpleMap(token, s, line);
          }
        }
        if (pairs) {
          map = new Map();
          this.assign(map, pairs, s, line);
        }
        if (map) {
          while (start < end && !this.lines[start].text) start++;
          return start < end ? this.object(start, end, this.lines[start].indent, s, map) : map;
        }
      }
      if (start < end) throw new TacitError("value and indented block", line.number);
      if (keyed && simpleListSchema(s) && !literal(token, s) && !bracketedContainer(token)) {
        const item = this.resolver.item(s);
        if (!container(item)) {
          const words = inlineListTokens(token, line.number);
          if (words?.length && (words.length > 1 || !token.startsWith('"'))) {
            return words.map(word => inlineScalar(word, item, line.number));
          }
        }
      }
      return this.inline(token, s, line.number);
    }
    while (start < end && !this.lines[start].text &&
      (!this.lines[start].comment || this.lines[start].indent <= line.indent)) start++;
    if (start === end && keyed && line.inlineComment !== undefined && !container(s)) {
      const hint = allows(s, "string") ? "value starts a comment; quote it" : "missing value; # starts a comment";
      throw new TacitError(hint, line.number);
    }
    return start === end ? empty(s, line.number) : this.block(start, end, s, line);
  }

  private simpleMap(text: string, schema: Effective, line: Line): JsonObject {
    const words = simpleListTokens(text, line.number, true);
    if (!words?.length || words.length % 2 !== 0) throw new TacitError("expected key-value pairs in inline map", line.number);
    const result: JsonObject = new Map();
    const pairs = [...this.mapPairs(words, line.number)];
    if (schema.schemaSyntax === "subschema" && pairs.some(([key]) => !schema.properties?.has(key))) {
      throw new TacitError("unknown keyword in bare subschema pairs; use explicit assignments or a JSON array", line.number);
    }
    this.assign(result, pairs, schema, line);
    return result;
  }

  private *mapPairs(words: string[], line: number): Iterable<[string, string]> {
    for (let index = 0; index < words.length; index += 2) {
      const key = bareMapKey(words[index]);
      const token = words[index + 1];
      if (!simpleMapKey(key) || !mapValueToken(token)) throw new TacitError("invalid inline map pair", line);
      if (key.includes("=") || (!token.startsWith('"') && !bracketedContainer(token) && token.includes("="))) {
        throw new TacitError(`mixed bare and named pairs; use key=value throughout or quote ${JSON.stringify(token)}`, line);
      }
      yield [key, token];
    }
  }

  private packedPairs(line: Line, schema: Effective): [string, string][] | undefined {
    const explicit = assignmentPairs(line.text, 1, line.number);
    if (explicit) return explicit;
    // A normal string value may consume the entire line. Only infer bare
    // pairs when the first declared property's schema rules that out.
    if (!schema.properties || line.text.startsWith('"') || tableHeader(line.text)) return;
    const key = bareMapKey(line.text.split(" ", 1)[0]);
    if (!schema.properties.has(key) || !canWrapList(this.resolver.property(schema, key))) return;
    const words = simpleListTokens(line.text, line.number, true);
    if (!words || words.length < 4 || words.length % 2 !== 0 || !simpleListWord(words[1])) return;
    for (let index = 0; index < words.length; index += 2) {
      if (!schema.properties.has(bareMapKey(words[index]))) return;
    }
    return [...this.mapPairs(words, line.number)];
  }

  private assign(result: JsonObject, pairs: Iterable<[string, string]>, schema: Effective, line: Line): void {
    for (const [key, token] of pairs) {
      if (result.has(key)) throw new TacitError(`duplicate key ${JSON.stringify(key)}`, line.number);
      const property = this.resolver.property(schema, key);
      result.set(key, this.at(key, line, () => schemaShorthand(token, property) ?? this.inline(token, property, line.number)));
    }
  }

  private block(start: number, end: number, s: Effective, parent: Line): Json {
    if (!container(s) && allows(s, "string")) {
      const indent = this.lines[start].indent;
      return this.lines.slice(start, end).flatMap(line => {
        if (line.comment && line.indent < indent) return [];
        if (!line.raw) return [""];
        if (line.indent < indent) throw new TacitError("text block dedented", line.number);
        return line.raw.split("\n").map((raw, index) => {
          this.textBlockLines.add(line.number + index);
          this.layout?.comments.delete(line.number + index);
          return raw.replace(/[ \r]+$/, "").slice(indent);
        });
      }).join("\n");
    }
    while (start < end && !this.lines[start].text) start++;
    if (start === end) return empty(s, parent.number);
    const { indent, text } = this.lines[start];
    if (allows(s, "array") && marker(text)) return this.array(start, end, indent, s);
    if (allows(s, "object")) return this.object(start, end, indent, s);
    if (allows(s, "array")) return this.array(start, end, indent, s);
    throw new TacitError("block not allowed for this schema", parent.number);
  }

  private object(
    start: number, end: number, indent: number, s: Effective, result: JsonObject = new Map(), record = false,
  ): JsonObject {
    for (let index = start; index < end;) {
      const line = this.lines[index++];
      if (!line.text) continue;
      this.requireIndent(line, indent);
      if (marker(line.text)) throw new TacitError("list item in object", line.number);
      const next = this.blockEnd(index, end, indent);
      const pairs = this.packedPairs(line, s);
      if (pairs) {
        if (next > index && !record) throw new TacitError("value and indented block", line.number);
        this.assign(result, pairs, s, line);
        if (next > index) {
          let child = index;
          while (!this.lines[child].text) child++;
          this.object(child, next, this.lines[child].indent, s, result);
        }
      } else {
        const [key, token] = splitKey(line);
        if (result.has(key)) throw new TacitError(`duplicate key ${JSON.stringify(key)}`, line.number);
        result.set(key, this.at(key, line, () =>
          this.member(token, index, next, this.resolver.property(s, key), line, true)));
      }
      index = next;
    }
    return result;
  }

  private requireIndent(line: Line, indent: number): void {
    if (line.indent !== indent) throw new TacitError(`expected indent ${indent}, got ${line.indent}`, line.number);
  }

  private array(start: number, end: number, indent: number, s: Effective): Json[] {
    const item = this.resolver.item(s);
    const first = this.lines[start];
    if (marker(first.text)) return this.marked(start, end, indent, item);
    if (only(item, "object")) {
      if (!tableHeader(first.text)) return this.groups(start, end, indent, item);
      if (this.lines.slice(start + 1, end).some(line => line.text && line.indent > indent)) {
        return this.extendedTable(start + 1, end, indent, item, this.tableKeys(first));
      }
    }
    const scalarLines = !container(item) || (only(item, "array") && !container(this.resolver.item(item)));
    const rows = this.lines.slice(start, end).flatMap(line => {
      if (!scalarLines || !line.raw.includes("\n")) return [line];
      // A scalar-only block still gives each physical line its own meaning.
      return scan(line.raw, false, line.number).map(part => ({
        ...part, start: line.start + part.start, end: line.start + part.end,
      }));
    }).filter(line => line.text);
    for (const line of rows) {
      this.requireIndent(line, indent);
      if (marker(line.text)) throw new TacitError("marker in an unmarked array", line.number);
    }
    if (only(item, "object")) {
      const keys = this.tableKeys(rows.shift()!);
      if (new Set(keys).size !== keys.length) throw new TacitError("duplicate table key", first.number);
      const columns = this.columnRanges(first, keys);
      return rows.map((line, index) => this.at(index, line, () => {
        if (columns) this.layout!.tableColumns.set(this.path, columns);
        const tokens = this.cells(line);
        if (tokens.length !== keys.length) throw new TacitError(`expected ${keys.length} cells, got ${tokens.length}`, line.number);
        return new Map(keys.map((key, index) => [key, this.inline(tokens[index], this.resolver.property(item, key), line.number)]));
      }));
    }
    if (only(item, "array")) {
      const cell = this.resolver.item(item);
      return rows.map((line, index) => this.at(index, line, () => this.cells(line).map(text => this.inline(text, cell, line.number))));
    }
    const values: Json[] = [];
    for (const line of rows) {
      const words = canWrapList(item) ? line.text.split(/ +/) : [line.text];
      for (const word of words.every(simpleListWord) ? words : [line.text]) {
        values.push(this.at(values.length, line, () => this.inline(word, item, line.number)));
      }
    }
    return values;
  }

  private extendedTable(start: number, end: number, indent: number, item: Effective, keys: string[]): Json[] {
    const header = this.lines[start - 1];
    if (new Set(keys).size !== keys.length) {
      throw new TacitError("duplicate table key", header.number);
    }
    const columns = this.columnRanges(header, keys);
    const rows: Json[] = [];
    for (let index = start; index < end;) {
      const line = this.lines[index++];
      if (!line.text) continue;
      this.requireIndent(line, indent);
      const tokens = simpleListTokens(line.text, line.number);
      if (marker(line.text) || !tokens || tokens.length > keys.length) {
        throw new TacitError("invalid table row", line.number);
      }
      const next = this.blockEnd(index, end, indent);
      rows.push(this.at(rows.length, line, () => {
        if (columns) this.layout!.tableColumns.set(this.path, columns);
        const record: JsonObject = new Map();
        this.assign(record, tokens.map((token, column) => [keys[column], token]), item, line);
        if (next > index) {
          let child = index;
          while (!this.lines[child].text) child++;
          this.object(child, next, this.lines[child].indent, item, record);
        }
        return record;
      }));
      index = next;
    }
    return rows;
  }

  private marked(start: number, end: number, indent: number, item: Effective): Json[] {
    const result: Json[] = [];
    for (let index = start; index < end;) {
      const line = this.lines[index];
      if (!line.text) { index++; continue; }
      this.requireIndent(line, indent);
      if (!marker(line.text)) throw new TacitError("expected list marker", line.number);
      const next = this.blockEnd(index + 1, end, indent);
      const token = line.text === "-" ? undefined : line.text.slice(2);
      result.push(this.at(result.length, line, () => {
        if (token && item.schemaSyntax === "subschema" && !literal(token, item)) {
          const prefix = token.split(" ", 1)[0];
          if (simpleListWord(prefix) && !prefix.endsWith(":") && !assignmentPairs(token, 1) &&
              (schemaTypeName(prefix) || schemaRefWord(prefix))) {
            const shorthand = this.subschemaHead(token, item, line);
            if (!shorthand) throw new TacitError("invalid marked subschema shorthand", line.number);
            let child = index + 1;
            while (child < next && !this.lines[child].text) child++;
            return child < next ? this.object(child, next, this.lines[child].indent, item, shorthand) : shorthand;
          }
          if (simpleListWord(token) && !assignmentPairs(token, 1) && !item.properties?.has(bareMapKey(token))) {
            throw new TacitError(`${JSON.stringify(token)} is not a JSON Schema type, keyword or reference`, line.number);
          }
        }
        if (token !== undefined && compact(item) && !literal(token, item) && !bracketedContainer(token) &&
            !(token.startsWith('"') && next === index + 1 && validJson(token))) {
          this.lines[index] = { ...line, indent: indent + 2, text: token, raw: " ".repeat(indent + 2) + token };
          return this.object(index, next, indent + 2, item);
        }
        return this.member(token, index + 1, next, item, line);
      }));
      index = next;
    }
    return result;
  }

  private groups(start: number, end: number, indent: number, item: Effective): Json[] {
    const result: Json[] = [];
    let group = start;
    let seen = new Set<string>();
    for (let index = start; index < end; index++) {
      const line = this.lines[index];
      if (!line.text || line.indent > indent) continue;
      this.requireIndent(line, indent);
      if (marker(line.text)) throw new TacitError("marker in an unmarked array", line.number);
      const keys = this.packedPairs(line, item)?.map(([key]) => key) ?? [splitKey(line)[0]];
      let previous = index - 1;
      while (previous >= group && this.lines[previous].comment) previous--;
      const blank = previous >= group && !this.lines[previous].text;
      if (index > group && (blank || keys.some(key => seen.has(key)))) {
        result.push(this.at(result.length, this.lines[group], () => this.object(group, index, indent, item, new Map(), true)));
        group = index;
        seen = new Set();
      }
      for (const key of keys) seen.add(key);
    }
    result.push(this.at(result.length, this.lines[group], () => this.object(group, end, indent, item, new Map(), true)));
    return result;
  }

  private columnRanges(line: Line, keys: string[]) {
    if (!this.layout) return;
    let offset = line.indent;
    return new Map(this.cells(line).map((token, index) => {
      const start = line.raw.indexOf(token, offset);
      offset = start + token.length;
      return [keys[index], { from: line.start + start, to: line.start + offset }];
    }));
  }

  private tableKeys(line: Line): string[] {
    return this.cells(line).map(key => {
      if (key.startsWith('"')) return splitKey({ ...line, text: key })[0];
      if (key.includes("=")) throw new TacitError("quote object keys containing =", line.number);
      return key;
    });
  }

  private cells(line: Line): string[] {
    let text = line.text;
    const result: string[] = [];
    while (text) {
      let size: number;
      if (text.startsWith('"')) {
        try { size = quotedLength(text); }
        catch { throw new TacitError("unterminated quoted cell", line.number); }
        if (size < text.length && !text.startsWith("  ", size)) {
          throw new TacitError("expected two spaces between cells", line.number);
        }
      } else {
        const boundary = bracketedEnd(text) ?? jsonContainerAt(text)?.end;
        if (boundary !== undefined && (boundary === text.length || text.startsWith("  ", boundary))) {
          size = boundary;
        } else {
          const gap = text.search(/ {2,}/);
          size = gap < 0 ? text.length : gap;
        }
      }
      result.push(text.slice(0, size));
      text = text.slice(size).replace(/^ +/, "");
    }
    return result;
  }
}

/** In an assignment value, a subschema can be a bare type name or a reference. */
function schemaShorthand(token: string, schema: Effective): JsonObject | undefined {
  if (schema.schemaSyntax !== "subschema" || token.startsWith('"') || bracketedContainer(token)) return;
  if (schemaTypeName(token) && !literal(token, schema)) return new Map([["type", token]]);
  if (schemaRefWord(token)) return new Map([["$ref", token]]);
}
